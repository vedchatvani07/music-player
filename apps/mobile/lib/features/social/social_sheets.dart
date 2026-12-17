import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../audio/audio_providers.dart';
import '../../core/social/collab_blend_service.dart';
import '../../core/theme/oled_tokens.dart';
import '../../data/models/track.dart';
import '../../theme/oled_theme.dart';
import '../../widgets/qr_code_card.dart';
import '../../widgets/track_artwork.dart';

void _showGlassSnack(BuildContext context, String text) {
  ScaffoldMessenger.maybeOf(context)
    ?..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        content: Text(text),
        behavior: SnackBarBehavior.floating,
      ),
    );
}

Future<CollabPlaylistDetails?> showJoinCollabSheet(
  BuildContext context,
  WidgetRef ref,
) {
  final codeController = TextEditingController();
  return showModalBottomSheet<CollabPlaylistDetails>(
    context: context,
    useRootNavigator: true,
    isScrollControlled: true,
    backgroundColor: OledTokens.obsidianElevated,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
    ),
    builder: (ctx) {
      var loading = false;
      return StatefulBuilder(
        builder: (ctx, setState) {
          final bottomInset = MediaQuery.viewInsetsOf(ctx).bottom;
          return Padding(
            padding: EdgeInsets.fromLTRB(20, 20, 20, bottomInset + 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text('Join Collaborative Playlist', style: OledTokens.sectionHeader),
                const SizedBox(height: 6),
                const Text(
                  'Enter the 6-character code shared by a friend to add and play songs together.',
                  style: OledTokens.microLabel,
                ),
                const SizedBox(height: 16),
                TextField(
                  controller: codeController,
                  textCapitalization: TextCapitalization.characters,
                  maxLength: 6,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 22,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 6,
                  ),
                  decoration: InputDecoration(
                    hintText: 'A7K9P2',
                    counterText: '',
                    filled: true,
                    fillColor: OledTokens.obsidianSurface,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: BorderSide(color: OledTheme.hairlineColor),
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                FilledButton(
                  onPressed: loading
                      ? null
                      : () async {
                          final code = codeController.text.trim().toUpperCase();
                          if (code.length != 6) {
                            _showGlassSnack(ctx, 'Enter a 6-character invite code.');
                            return;
                          }
                          setState(() => loading = true);
                          final res = await ref
                              .read(collabBlendServiceProvider)
                              .joinCollabPlaylist(code);
                          if (!ctx.mounted) return;
                          setState(() => loading = false);
                          if (!res.ok || res.details == null) {
                            _showGlassSnack(
                              ctx,
                              res.error ?? 'Could not join collaborative playlist.',
                            );
                            return;
                          }
                          ref.invalidate(collabPlaylistsProvider);
                          Navigator.of(ctx).pop(res.details);
                        },
                  style: FilledButton.styleFrom(
                    backgroundColor: Colors.white,
                    foregroundColor: OledTokens.oledBlack,
                    minimumSize: const Size.fromHeight(48),
                  ),
                  child: Text(
                    loading ? 'Joining...' : 'Join Playlist',
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                ),
              ],
            ),
          );
        },
      );
    },
  );
}

Future<CollabPlaylistDetails?> showCollabManageSheet(
  BuildContext context,
  WidgetRef ref, {
  required CollabPlaylistDetails details,
  String? currentUserId,
}) {
  return showModalBottomSheet<CollabPlaylistDetails>(
    context: context,
    useRootNavigator: true,
    isScrollControlled: true,
    backgroundColor: OledTokens.obsidianElevated,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
    ),
    builder: (sheetContext) {
      var current = details;
      var busy = false;
      final isOwner = currentUserId != null && current.ownerId == currentUserId;
      return StatefulBuilder(
        builder: (innerContext, setState) {
          return SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 20, 20, 24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(current.name, style: OledTokens.sectionHeader),
                  const SizedBox(height: 4),
                  Text(
                    '${current.members.length} collaborator${current.members.length == 1 ? '' : 's'}',
                    style: OledTokens.microLabel,
                  ),
                  const SizedBox(height: 14),
                  Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: OledTokens.obsidianSurface,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: OledTheme.hairlineColor),
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text('INVITE CODE', style: OledTokens.microLabel),
                              const SizedBox(height: 2),
                              Text(
                                current.inviteCode,
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 22,
                                  fontWeight: FontWeight.w800,
                                  letterSpacing: 4,
                                ),
                              ),
                            ],
                          ),
                        ),
                        IconButton(
                          tooltip: 'Show QR Code',
                          onPressed: current.inviteCode.isEmpty
                              ? null
                              : () => unawaited(
                                  showQrShareSheet(
                                    innerContext,
                                    title: 'Collaborative Playlist QR',
                                    subtitle:
                                        'Friends can scan to join "${current.name}"',
                                    payload:
                                        'melo://collab/${current.inviteCode}',
                                    badgeText: current.inviteCode,
                                  ),
                                ),
                          icon: const Icon(
                            Icons.qr_code_2_rounded,
                            color: Colors.white,
                            size: 20,
                          ),
                        ),
                        FilledButton.tonalIcon(
                          onPressed: () {
                            Clipboard.setData(ClipboardData(text: current.inviteCode));
                            _showGlassSnack(
                              innerContext,
                              'Copied code ${current.inviteCode}',
                            );
                          },
                          icon: const Icon(Icons.copy_rounded, size: 16),
                          label: const Text('Copy'),
                        ),
                      ],
                    ),
                  ),
                  if (isOwner) ...[
                    const SizedBox(height: 10),
                    SwitchListTile.adaptive(
                      contentPadding: EdgeInsets.zero,
                      title: const Text(
                        'Lock editing to owner',
                        style: OledTokens.trackTitle,
                      ),
                      subtitle: const Text(
                        'Only you can add or remove tracks while locked',
                        style: OledTokens.microLabel,
                      ),
                      value: current.isLocked,
                      onChanged: busy
                          ? null
                          : (val) async {
                              setState(() => busy = true);
                              final res = await ref
                                  .read(collabBlendServiceProvider)
                                  .updateCollabSettings(
                                    playlistId: current.id,
                                    isLocked: val,
                                  );
                              if (!innerContext.mounted) return;
                              setState(() {
                                busy = false;
                                if (res.ok && res.details != null) {
                                  current = res.details!;
                                }
                              });
                              ref.invalidate(collabPlaylistsProvider);
                            },
                    ),
                  ],
                  const SizedBox(height: 8),
                  const Text('Members', style: OledTokens.microLabel),
                  const SizedBox(height: 6),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 220),
                    child: ListView.builder(
                      shrinkWrap: true,
                      itemCount: current.members.length,
                      itemBuilder: (context, index) {
                        final m = current.members[index];
                        return ListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          leading: CircleAvatar(
                            radius: 16,
                            backgroundColor: const Color(0xFF06B6D4).withValues(alpha: 0.2),
                            child: Text(
                              m.username.isNotEmpty ? m.username[0].toUpperCase() : 'L',
                              style: const TextStyle(
                                color: Color(0xFF67E8F9),
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          title: Text(m.username, style: OledTokens.trackTitle),
                          subtitle: Text(m.role, style: OledTokens.microLabel),
                          trailing: isOwner && m.userId != current.ownerId
                              ? IconButton(
                                  icon: const Icon(
                                    Icons.person_remove_outlined,
                                    size: 18,
                                    color: Colors.redAccent,
                                  ),
                                  onPressed: busy
                                      ? null
                                      : () async {
                                          setState(() => busy = true);
                                          final res = await ref
                                              .read(collabBlendServiceProvider)
                                              .updateCollabSettings(
                                                playlistId: current.id,
                                                removeUserId: m.userId,
                                              );
                                          if (!innerContext.mounted) return;
                                          setState(() {
                                            busy = false;
                                            if (res.ok && res.details != null) {
                                              current = res.details!;
                                            }
                                          });
                                        },
                                )
                              : null,
                        );
                      },
                    ),
                  ),
                  if (isOwner) ...[
                    const SizedBox(height: 12),
                    OutlinedButton.icon(
                      onPressed: busy
                          ? null
                          : () async {
                              final confirm = await showDialog<bool>(
                                context: innerContext,
                                useRootNavigator: true,
                                builder: (dialogCtx) => AlertDialog(
                                  backgroundColor: OledTokens.obsidianElevated,
                                  title: const Text(
                                    'Remove Collaboration?',
                                    style: OledTokens.sectionHeader,
                                  ),
                                  content: Text(
                                    'Your playlist stays in your library as a personal playlist. Collaborators keep a personal copy, and shared sync ends permanently.',
                                    style: OledTokens.trackSubtitle,
                                  ),
                                  actions: [
                                    TextButton(
                                      onPressed: () =>
                                          Navigator.of(dialogCtx).pop(false),
                                      child: const Text('Cancel'),
                                    ),
                                    FilledButton(
                                      style: FilledButton.styleFrom(
                                        backgroundColor: OledTokens.statusDanger,
                                        foregroundColor: Colors.white,
                                      ),
                                      onPressed: () =>
                                          Navigator.of(dialogCtx).pop(true),
                                      child: const Text('Remove Collaboration'),
                                    ),
                                  ],
                                ),
                              );
                              if (confirm != true || !sheetContext.mounted) return;
                              if (innerContext.mounted) {
                                setState(() => busy = true);
                              }
                              final res = await ref
                                  .read(collabBlendServiceProvider)
                                  .removeCollaborationAsOwner(
                                    playlistId: current.id,
                                    playlistName: current.name,
                                    libraryDao: ref.read(libraryDaoProvider),
                                    tracksDao: ref.read(tracksDaoProvider),
                                  );
                              if (innerContext.mounted) {
                                setState(() => busy = false);
                              }
                              if (!res.ok) {
                                if (sheetContext.mounted) {
                                  _showGlassSnack(
                                    sheetContext,
                                    res.error ??
                                        'Could not remove collaboration.',
                                  );
                                }
                                return;
                              }
                              ref.invalidate(collabPlaylistsProvider);
                              ref.invalidate(playlistsStreamProvider);
                              if (sheetContext.mounted) {
                                final sheetRoute = ModalRoute.of(sheetContext);
                                final sheetNav = Navigator.of(sheetContext);
                                if (sheetRoute != null && sheetRoute.isActive) {
                                  if (sheetRoute.isCurrent) {
                                    sheetNav.pop();
                                  } else {
                                    sheetNav.removeRoute(sheetRoute);
                                  }
                                }
                              }
                              if (context.mounted) {
                                _showGlassSnack(
                                  context,
                                  'Collaboration removed — playlist is private again',
                                );
                              }
                            },
                      style: OutlinedButton.styleFrom(
                        foregroundColor: OledTokens.statusDanger,
                        side: BorderSide(
                          color: OledTokens.statusDanger.withValues(alpha: 0.5),
                        ),
                        minimumSize: const Size.fromHeight(44),
                      ),
                      icon: const Icon(Icons.link_off_rounded, size: 18),
                      label: const Text('Remove Collaboration'),
                    ),
                  ],
                ],
              ),
            ),
          );
        },
      );
    },
  );
}

Future<FriendBlendModel?> showCreateOrJoinBlendSheet(
  BuildContext context,
  WidgetRef ref,
) {
  final codeController = TextEditingController();
  return showModalBottomSheet<FriendBlendModel>(
    context: context,
    useRootNavigator: true,
    isScrollControlled: true,
    backgroundColor: OledTokens.obsidianElevated,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
    ),
    builder: (ctx) {
      var busy = false;
      return StatefulBuilder(
        builder: (ctx, setState) {
          final bottomInset = MediaQuery.viewInsetsOf(ctx).bottom;
          return Padding(
            padding: EdgeInsets.fromLTRB(20, 20, 20, bottomInset + 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text('Friend Blend', style: OledTokens.sectionHeader),
                const SizedBox(height: 6),
                const Text(
                  'Combine your music taste with a friend into a shared playlist with Match % insights.',
                  style: OledTokens.microLabel,
                ),
                const SizedBox(height: 16),
                FilledButton(
                  onPressed: busy
                      ? null
                      : () async {
                          setState(() => busy = true);
                          final res = await ref
                              .read(collabBlendServiceProvider)
                              .createFriendBlend();
                          if (!ctx.mounted) return;
                          setState(() => busy = false);
                          if (!res.ok || res.blend == null) {
                            _showGlassSnack(
                              ctx,
                              res.error ?? 'Could not create Friend Blend.',
                            );
                            return;
                          }
                          ref.invalidate(friendBlendsProvider);
                          Navigator.of(ctx).pop(res.blend);
                        },
                  style: FilledButton.styleFrom(
                    backgroundColor: Colors.white,
                    foregroundColor: OledTokens.oledBlack,
                    minimumSize: const Size.fromHeight(46),
                  ),
                  child: Text(
                    busy ? 'Creating...' : 'Create New Blend Invite',
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                ),
                const SizedBox(height: 14),
                const Center(
                  child: Text('OR ENTER A FRIEND CODE', style: OledTokens.microLabel),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: codeController,
                  textCapitalization: TextCapitalization.characters,
                  maxLength: 6,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 20,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 5,
                  ),
                  decoration: InputDecoration(
                    hintText: 'B4M2Q8',
                    counterText: '',
                    filled: true,
                    fillColor: OledTokens.obsidianSurface,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: BorderSide(color: OledTheme.hairlineColor),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                OutlinedButton(
                  onPressed: busy
                      ? null
                      : () async {
                          final code = codeController.text.trim().toUpperCase();
                          if (code.length != 6) {
                            _showGlassSnack(ctx, 'Enter a 6-character Blend code.');
                            return;
                          }
                          setState(() => busy = true);
                          final res = await ref
                              .read(collabBlendServiceProvider)
                              .joinFriendBlend(code);
                          if (!ctx.mounted) return;
                          setState(() => busy = false);
                          if (!res.ok || res.blend == null) {
                            _showGlassSnack(
                              ctx,
                              res.error ?? 'Could not join Friend Blend.',
                            );
                            return;
                          }
                          ref.invalidate(friendBlendsProvider);
                          Navigator.of(ctx).pop(res.blend);
                        },
                  style: OutlinedButton.styleFrom(
                    foregroundColor: Colors.white,
                    side: BorderSide(color: OledTheme.hairlineColor),
                    minimumSize: const Size.fromHeight(46),
                  ),
                  child: const Text('Join Friend Blend'),
                ),
              ],
            ),
          );
        },
      );
    },
  );
}

Future<void> showBlendDetailSheet(
  BuildContext context,
  WidgetRef ref,
  FriendBlendModel initialBlend,
) {
  return showModalBottomSheet<void>(
    context: context,
    useRootNavigator: true,
    isScrollControlled: true,
    backgroundColor: OledTokens.obsidianElevated,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
    ),
    builder: (ctx) {
      var blend = initialBlend;
      var refreshing = false;
      return StatefulBuilder(
        builder: (ctx, setState) {
          return DraggableScrollableSheet(
            expand: false,
            initialChildSize: 0.78,
            maxChildSize: 0.94,
            minChildSize: 0.5,
            builder: (ctx, scrollCtrl) {
              return Padding(
                padding: const EdgeInsets.fromLTRB(18, 18, 18, 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(blend.displayTitle, style: OledTokens.sectionHeader),
                              const SizedBox(height: 4),
                              Wrap(
                                spacing: 8,
                                children: [
                                  if (!blend.isPending)
                                    Text(
                                      '${blend.matchPercent}% Match',
                                      style: const TextStyle(
                                        color: Color(0xFFE879F9),
                                        fontWeight: FontWeight.w700,
                                        fontSize: 12.5,
                                      ),
                                    ),
                                  if (blend.sharedVibeLabel.isNotEmpty)
                                    Text(
                                      blend.sharedVibeLabel,
                                      style: const TextStyle(
                                        color: Color(0xFF67E8F9),
                                        fontWeight: FontWeight.w600,
                                        fontSize: 12.5,
                                      ),
                                    ),
                                ],
                              ),
                            ],
                          ),
                        ),
                        IconButton(
                          icon: const Icon(Icons.qr_code_2_rounded, color: Colors.white),
                          tooltip: 'Show QR Code',
                          onPressed: () => unawaited(
                            showQrShareSheet(
                              ctx,
                              title: 'Friend Blend QR',
                              subtitle:
                                  'Scan to merge music taste with ${blend.displayTitle}',
                              payload: 'melo://blend/${blend.inviteCode}',
                              badgeText: blend.inviteCode,
                            ),
                          ),
                        ),
                        IconButton(
                          icon: const Icon(Icons.copy_rounded, color: Colors.white),
                          tooltip: 'Copy code',
                          onPressed: () {
                            Clipboard.setData(ClipboardData(text: blend.inviteCode));
                            _showGlassSnack(ctx, 'Copied code ${blend.inviteCode}');
                          },
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        if (!blend.isPending && blend.tracks.isNotEmpty)
                          Expanded(
                            child: FilledButton.icon(
                              onPressed: () {
                                final q = blend.tracks.map((e) => e.track).toList();
                                unawaited(
                                  ref.read(audioHandlerProvider).playQueue(
                                    q,
                                    initialIndex: 0,
                                  ),
                                );
                              },
                              style: FilledButton.styleFrom(
                                backgroundColor: Colors.white,
                                foregroundColor: OledTokens.oledBlack,
                              ),
                              icon: const Icon(Icons.play_arrow_rounded),
                              label: const Text('Play Blend'),
                            ),
                          ),
                        if (!blend.isPending && blend.tracks.isNotEmpty)
                          const SizedBox(width: 8),
                        if (!blend.isPending)
                          OutlinedButton.icon(
                            onPressed: refreshing || blend.refreshesRemaining <= 0
                                ? null
                                : () async {
                                    setState(() => refreshing = true);
                                    final res = await ref
                                        .read(collabBlendServiceProvider)
                                        .refreshFriendBlend(blend.id);
                                    if (!ctx.mounted) return;
                                    setState(() {
                                      refreshing = false;
                                      if (res.ok && res.blend != null) {
                                        blend = res.blend!;
                                      }
                                    });
                                    ref.invalidate(friendBlendsProvider);
                                    if (!res.ok) {
                                      _showGlassSnack(
                                        ctx,
                                        res.error ?? 'Could not refresh Blend.',
                                      );
                                    }
                                  },
                            style: OutlinedButton.styleFrom(
                              foregroundColor: Colors.white,
                              side: BorderSide(color: OledTheme.hairlineColor),
                            ),
                            icon: const Icon(Icons.refresh_rounded, size: 17),
                            label: Text(
                              refreshing
                                  ? 'Refreshing'
                                  : 'Refresh (${blend.refreshesRemaining})',
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Expanded(
                      child: blend.tracks.isEmpty
                          ? Center(
                              child: Text(
                                'Share code ${blend.inviteCode} with a friend to generate your shared mix.',
                                textAlign: TextAlign.center,
                                style: OledTokens.trackSubtitle,
                              ),
                            )
                          : ListView.builder(
                              controller: scrollCtrl,
                              itemCount: blend.tracks.length,
                              itemBuilder: (context, index) {
                                final item = blend.tracks[index];
                                return ListTile(
                                  contentPadding: const EdgeInsets.symmetric(vertical: 2),
                                  leading: TrackArtwork(
                                    artworkUrl: item.track.artworkUrl,
                                    size: 46,
                                    radius: 10,
                                  ),
                                  title: Text(
                                    item.track.title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: OledTokens.trackTitle,
                                  ),
                                  subtitle: Text(
                                    item.track.artist,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: OledTokens.microLabel,
                                  ),
                                  trailing: item.originLabel.isNotEmpty
                                      ? Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 8,
                                            vertical: 4,
                                          ),
                                          decoration: BoxDecoration(
                                            color: OledTokens.obsidianSurface,
                                            borderRadius: BorderRadius.circular(12),
                                            border: Border.all(color: OledTheme.hairlineColor),
                                          ),
                                          child: Text(
                                            item.originLabel,
                                            style: const TextStyle(
                                              fontSize: 10.5,
                                              fontWeight: FontWeight.w600,
                                              color: Colors.white,
                                            ),
                                          ),
                                        )
                                      : null,
                                  onTap: () {
                                    final q = blend.tracks.map((e) => e.track).toList();
                                    unawaited(
                                      ref.read(audioHandlerProvider).playQueue(
                                        q,
                                        initialIndex: index,
                                      ),
                                    );
                                  },
                                );
                              },
                            ),
                    ),
                  ],
                ),
              );
            },
          );
        },
      );
    },
  );
}

// ── Sonic Time Capsule Static UI (Zero animations) ────────────────────────────

class TimeCapsuleCard extends StatefulWidget {
  const TimeCapsuleCard({
    super.key,
    required this.capsule,
    required this.onTapUnlocked,
    required this.onDelete,
  });

  final TimeCapsuleModel capsule;
  final VoidCallback onTapUnlocked;
  final VoidCallback onDelete;

  @override
  State<TimeCapsuleCard> createState() => _TimeCapsuleCardState();
}

class _TimeCapsuleCardState extends State<TimeCapsuleCard> {
  Timer? _timer;
  int _nowMs = DateTime.now().millisecondsSinceEpoch;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) {
        setState(() => _nowMs = DateTime.now().millisecondsSinceEpoch);
      }
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  String _formatCountdown(int unlockAtMs) {
    final diffMs = unlockAtMs - _nowMs;
    if (diffMs <= 0) return 'Ready';
    final secs = diffMs ~/ 1000;
    final days = secs ~/ 86400;
    final hrs = (secs % 86400) ~/ 3600;
    final mins = (secs % 3600) ~/ 60;
    final remSec = secs % 60;
    String two(int n) => n.toString().padLeft(2, '0');
    if (days > 0) return '${days}d ${two(hrs)}h ${two(mins)}m';
    return '${two(hrs)}:${two(mins)}:${two(remSec)}';
  }

  String _formatDateLabel(int ms) {
    final dt = DateTime.fromMillisecondsSinceEpoch(ms);
    const months = [
      'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
      'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
    ];
    return '${months[dt.month - 1]} ${dt.day}, ${dt.year}';
  }

  @override
  Widget build(BuildContext context) {
    final unlocked = widget.capsule.isUnlocked(_nowMs);
    return Material(
      color: OledTokens.obsidianElevated,
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: () {
          if (!unlocked) {
            _showGlassSnack(
              context,
              'Sealed until ${_formatDateLabel(widget.capsule.unlockAtMs)}',
            );
            return;
          }
          widget.onTapUnlocked();
        },
        child: Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: OledTheme.hairlineColor),
          ),
          child: Row(
            children: [
              Icon(
                unlocked ? Icons.lock_open_rounded : Icons.lock_outline_rounded,
                color: unlocked ? OledTokens.statusSuccess : const Color(0xFFFBBF24),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      widget.capsule.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: OledTokens.trackTitle,
                    ),
                    const SizedBox(height: 2),
                    Text(
                      unlocked
                          ? '${widget.capsule.tracks.length} songs · Open Capsule'
                          : 'Sealed until ${_formatDateLabel(widget.capsule.unlockAtMs)}',
                      style: OledTokens.microLabel,
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              if (unlocked)
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  decoration: BoxDecoration(
                    color: OledTokens.statusSuccess,
                    borderRadius: BorderRadius.circular(99),
                  ),
                  child: const Text(
                    'Open Capsule',
                    style: TextStyle(
                      color: OledTokens.oledBlack,
                      fontSize: 11.5,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                )
              else
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  decoration: BoxDecoration(
                    color: OledTokens.obsidianSurface,
                    borderRadius: BorderRadius.circular(99),
                    border: Border.all(color: OledTheme.hairlineColor),
                  ),
                  child: Text(
                    _formatCountdown(widget.capsule.unlockAtMs),
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 11.5,
                      fontWeight: FontWeight.w700,
                      fontFeatures: [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
              IconButton(
                tooltip: 'Share QR',
                icon: const Icon(Icons.qr_code_2_rounded, size: 18),
                color: OledTokens.textSecondary,
                onPressed: () {
                  final payload = TimeCapsuleModel.encodeLink(
                    title: widget.capsule.title,
                    note: widget.capsule.note,
                    unlockAtMs: widget.capsule.unlockAtMs,
                    tracks: widget.capsule.tracks,
                  );
                  unawaited(
                    showQrShareSheet(
                      context,
                      title: 'Time Capsule QR',
                      subtitle:
                          'Share to let a friend import "${widget.capsule.title}"',
                      payload: payload,
                    ),
                  );
                },
              ),
              IconButton(
                icon: const Icon(Icons.delete_outline_rounded, size: 18),
                color: OledTokens.textSecondary,
                onPressed: widget.onDelete,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

Future<void> showSealTimeCapsuleSheet(
  BuildContext context,
  WidgetRef ref, {
  required List<Track> candidateTracks,
}) {
  return showModalBottomSheet<void>(
    context: context,
    useRootNavigator: true,
    isScrollControlled: true,
    backgroundColor: OledTokens.obsidianElevated,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
    ),
    builder: (_) => _SealTimeCapsuleSheet(candidateTracks: candidateTracks),
  );
}

class _SealTimeCapsuleSheet extends ConsumerStatefulWidget {
  const _SealTimeCapsuleSheet({required this.candidateTracks});

  final List<Track> candidateTracks;

  @override
  ConsumerState<_SealTimeCapsuleSheet> createState() =>
      _SealTimeCapsuleSheetState();
}

class _SealTimeCapsuleSheetState extends ConsumerState<_SealTimeCapsuleSheet> {
  final TextEditingController _titleCtrl = TextEditingController();
  final TextEditingController _noteCtrl = TextEditingController();
  final TextEditingController _linkCtrl = TextEditingController();
  final TextEditingController _songSearchCtrl = TextEditingController();

  String _selectedPreset = '1m';
  late DateTime _unlockAt;
  bool _searchMode = true;
  bool _searchingSongs = false;
  Timer? _searchDebounce;
  CancelToken? _searchCancelToken;
  List<Track> _catalogResults = const [];
  final List<Track> _picked = <Track>[];

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    _unlockAt = DateTime(now.year, now.month + 1, now.day, 9, 0);
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _searchCancelToken?.cancel();
    _titleCtrl.dispose();
    _noteCtrl.dispose();
    _linkCtrl.dispose();
    _songSearchCtrl.dispose();
    super.dispose();
  }

  String _formatDate(DateTime d) {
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

  void _selectPreset(String preset) {
    final now = DateTime.now();
    setState(() {
      _selectedPreset = preset;
      _unlockAt = switch (preset) {
        '6m' => DateTime(now.year, now.month + 6, now.day, 9, 0),
        '1y' => DateTime(now.year + 1, now.month, now.day, 9, 0),
        _ => DateTime(now.year, now.month + 1, now.day, 9, 0),
      };
    });
  }

  Future<void> _pickCustomDate() async {
    final now = DateTime.now();
    final first = DateTime(now.year, now.month, now.day).add(
      const Duration(days: 1),
    );
    final initial = _unlockAt.isBefore(first) ? first : _unlockAt;
    final picked = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: first,
      lastDate: DateTime(now.year + 10, 12, 31),
    );
    if (picked == null || !mounted) return;
    setState(() {
      _selectedPreset = 'custom';
      _unlockAt = DateTime(picked.year, picked.month, picked.day, 9, 0);
    });
  }

  void _onSongSearchChanged(String raw) {
    final q = raw.trim();
    _searchDebounce?.cancel();
    _searchCancelToken?.cancel();
    if (q.isEmpty) {
      setState(() {
        _searchingSongs = false;
        _catalogResults = const [];
      });
      return;
    }
    setState(() => _searchingSongs = true);
    _searchDebounce = Timer(const Duration(milliseconds: 320), () {
      final token = CancelToken();
      _searchCancelToken = token;
      unawaited(() async {
        try {
          final results = await ref
              .read(streamResolverProvider)
              .searchAll(q, cancelToken: token);
          if (!mounted || token.isCancelled) return;
          setState(() {
            _catalogResults = results.take(25).toList(growable: false);
            _searchingSongs = false;
          });
        } catch (_) {
          if (!mounted || token.isCancelled) return;
          setState(() => _searchingSongs = false);
        }
      }());
    });
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;
    final visibleList = _searchMode
        ? _catalogResults
        : widget.candidateTracks.take(25).toList(growable: false);

    return SafeArea(
      child: Padding(
        padding: EdgeInsets.fromLTRB(20, 18, 20, bottomInset + 20),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text('Seal Time Capsule', style: OledTokens.sectionHeader),
              const SizedBox(height: 4),
              const Text(
                'Pick 1–5 songs and seal them with a note until a future date.',
                style: OledTokens.microLabel,
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _titleCtrl,
                decoration: InputDecoration(
                  hintText: 'Capsule title (e.g. Late Night 2026)',
                  filled: true,
                  fillColor: OledTokens.obsidianSurface,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: BorderSide(color: OledTheme.hairlineColor),
                  ),
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _noteCtrl,
                maxLines: 2,
                decoration: InputDecoration(
                  hintText: 'Personal note for your future self...',
                  filled: true,
                  fillColor: OledTokens.obsidianSurface,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: BorderSide(color: OledTheme.hairlineColor),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  for (final opt in const [
                    ('1m', '1 Month'),
                    ('6m', '6 Months'),
                    ('1y', '1 Year'),
                    ('custom', 'Custom Date'),
                  ])
                    ChoiceChip(
                      label: Text(
                        opt.$1 == 'custom' && _selectedPreset == 'custom'
                            ? _formatDate(_unlockAt)
                            : opt.$2,
                      ),
                      selected: _selectedPreset == opt.$1,
                      onSelected: (_) {
                        if (opt.$1 == 'custom') {
                          unawaited(_pickCustomDate());
                        } else {
                          _selectPreset(opt.$1);
                        }
                      },
                    ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                'Unlocks on ${_formatDate(_unlockAt)}',
                style: const TextStyle(
                  color: Color(0xFFFBBF24),
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 12),
              Text('Songs (${_picked.length}/5)', style: OledTokens.microLabel),
              if (_picked.isNotEmpty) ...[
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final p in _picked)
                      InputChip(
                        label: Text(
                          p.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 12),
                        ),
                        onDeleted: () => setState(
                          () => _picked.removeWhere((item) => item.id == p.id),
                        ),
                      ),
                  ],
                ),
              ],
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: ChoiceChip(
                      label: const Center(child: Text('Search Any Song')),
                      selected: _searchMode,
                      onSelected: (_) => setState(() => _searchMode = true),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: ChoiceChip(
                      label: const Center(child: Text('Your Library')),
                      selected: !_searchMode,
                      onSelected: (_) => setState(() => _searchMode = false),
                    ),
                  ),
                ],
              ),
              if (_searchMode) ...[
                const SizedBox(height: 8),
                TextField(
                  controller: _songSearchCtrl,
                  onChanged: _onSongSearchChanged,
                  style: OledTokens.trackTitle,
                  decoration: InputDecoration(
                    isDense: true,
                    prefixIcon: const Icon(Icons.search_rounded, size: 18),
                    suffixIcon: _searchingSongs
                        ? const Padding(
                            padding: EdgeInsets.all(10),
                            child: SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            ),
                          )
                        : null,
                    hintText: 'Search catalog for any song...',
                    filled: true,
                    fillColor: OledTokens.obsidianSurface,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: BorderSide(color: OledTheme.hairlineColor),
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 6),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 175),
                child: visibleList.isEmpty
                    ? Padding(
                        padding: const EdgeInsets.symmetric(vertical: 18),
                        child: Center(
                          child: Text(
                            _searchMode
                                ? (_searchingSongs
                                      ? 'Searching...'
                                      : (_songSearchCtrl.text.trim().isEmpty
                                            ? 'Type a song or artist to add from the full catalog'
                                            : 'No matching songs found'))
                                : 'No library songs yet — switch to Search Any Song',
                            style: OledTokens.microLabel,
                            textAlign: TextAlign.center,
                          ),
                        ),
                      )
                    : ListView.builder(
                        shrinkWrap: true,
                        itemCount: visibleList.length,
                        itemBuilder: (context, index) {
                          final tr = visibleList[index];
                          final selected = _picked.any((p) => p.id == tr.id);
                          return ListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            leading: TrackArtwork(
                              artworkUrl: tr.artworkUrl,
                              size: 38,
                              radius: 8,
                            ),
                            title: Text(
                              tr.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: OledTokens.trackTitle,
                            ),
                            subtitle: Text(
                              tr.artist,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: OledTokens.microLabel,
                            ),
                            trailing: Icon(
                              selected
                                  ? Icons.check_circle_rounded
                                  : Icons.add_circle_outline_rounded,
                              color: selected
                                  ? OledTokens.statusSuccess
                                  : Colors.white54,
                            ),
                            onTap: () {
                              setState(() {
                                if (selected) {
                                  _picked.removeWhere((p) => p.id == tr.id);
                                } else if (_picked.length < 5) {
                                  _picked.add(tr);
                                }
                              });
                            },
                          );
                        },
                      ),
              ),
              const SizedBox(height: 12),
              FilledButton(
                onPressed: () async {
                  final title = _titleCtrl.text.trim();
                  if (title.isEmpty || _picked.isEmpty) {
                    _showGlassSnack(context, 'Add a title and pick 1 to 5 songs.');
                    return;
                  }
                  await ref.read(timeCapsuleRepositoryProvider).createCapsule(
                        title: title,
                        note: _noteCtrl.text,
                        tracks: _picked,
                        unlockAtMs: _unlockAt.millisecondsSinceEpoch,
                      );
                  ref.invalidate(timeCapsulesProvider);
                  if (context.mounted) Navigator.of(context).pop();
                },
                style: FilledButton.styleFrom(
                  backgroundColor: Colors.white,
                  foregroundColor: OledTokens.oledBlack,
                  minimumSize: const Size.fromHeight(46),
                ),
                child: const Text(
                  'Seal Capsule',
                  style: TextStyle(fontWeight: FontWeight.w700),
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _linkCtrl,
                      decoration: InputDecoration(
                        isDense: true,
                        hintText: 'Paste melo://capsule?d=...',
                        filled: true,
                        fillColor: OledTokens.obsidianSurface,
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide: BorderSide(color: OledTheme.hairlineColor),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  OutlinedButton(
                    onPressed: () async {
                      final decoded = TimeCapsuleModel.decodeLink(
                        _linkCtrl.text,
                      );
                      if (decoded == null) {
                        _showGlassSnack(context, 'Invalid Time Capsule link.');
                        return;
                      }
                      await ref
                          .read(timeCapsuleRepositoryProvider)
                          .createCapsule(
                            title: decoded.title,
                            note: decoded.note,
                            tracks: decoded.tracks,
                            unlockAtMs: decoded.unlockAtMs,
                          );
                      ref.invalidate(timeCapsulesProvider);
                      if (context.mounted) Navigator.of(context).pop();
                    },
                    child: const Text('Add'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

Future<void> showTimeCapsuleOpenSheet(
  BuildContext context,
  WidgetRef ref,
  TimeCapsuleModel capsule,
) {
  unawaited(ref.read(timeCapsuleRepositoryProvider).markOpened(capsule.id));
  ref.invalidate(timeCapsulesProvider);
  return showModalBottomSheet<void>(
    context: context,
    useRootNavigator: true,
    isScrollControlled: true,
    backgroundColor: OledTokens.obsidianElevated,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
    ),
    builder: (ctx) {
      return SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 20, 20, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(capsule.title, style: OledTokens.sectionHeader),
              if (capsule.note.trim().isNotEmpty) ...[
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: OledTokens.obsidianSurface,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: OledTheme.hairlineColor),
                  ),
                  child: Text(capsule.note, style: OledTokens.trackSubtitle),
                ),
              ],
              const SizedBox(height: 12),
              for (var i = 0; i < capsule.tracks.length; i++)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: TrackArtwork(
                    artworkUrl: capsule.tracks[i].artworkUrl,
                    size: 44,
                    radius: 10,
                  ),
                  title: Text(
                    capsule.tracks[i].title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: OledTokens.trackTitle,
                  ),
                  subtitle: Text(
                    capsule.tracks[i].artist,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: OledTokens.microLabel,
                  ),
                  onTap: () {
                    unawaited(
                      ref.read(audioHandlerProvider).playQueue(
                        capsule.tracks,
                        initialIndex: i,
                      ),
                    );
                  },
                ),
              const SizedBox(height: 12),
              Row(
                children: [
                  OutlinedButton.icon(
                    onPressed: () {
                      final link = TimeCapsuleModel.encodeLink(
                        title: capsule.title,
                        note: capsule.note,
                        unlockAtMs: capsule.unlockAtMs,
                        tracks: capsule.tracks,
                      );
                      Clipboard.setData(ClipboardData(text: link));
                      _showGlassSnack(ctx, 'Copied share link');
                    },
                    icon: const Icon(Icons.copy_rounded, size: 16),
                    label: const Text('Copy'),
                  ),
                  const SizedBox(width: 8),
                  IconButton(
                    tooltip: 'Show QR Code',
                    onPressed: () {
                      final link = TimeCapsuleModel.encodeLink(
                        title: capsule.title,
                        note: capsule.note,
                        unlockAtMs: capsule.unlockAtMs,
                        tracks: capsule.tracks,
                      );
                      unawaited(
                        showQrShareSheet(
                          ctx,
                          title: 'Time Capsule QR',
                          subtitle:
                              'Friends can scan to import "${capsule.title}"',
                          payload: link,
                        ),
                      );
                    },
                    icon: const Icon(
                      Icons.qr_code_2_rounded,
                      color: Colors.white,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: () {
                        unawaited(
                          ref.read(audioHandlerProvider).playQueue(
                            capsule.tracks,
                            initialIndex: 0,
                          ),
                        );
                        Navigator.of(ctx).pop();
                      },
                      style: FilledButton.styleFrom(
                        backgroundColor: Colors.white,
                        foregroundColor: OledTokens.oledBlack,
                      ),
                      icon: const Icon(Icons.play_arrow_rounded),
                      label: const Text('Play All'),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      );
    },
  );
}
