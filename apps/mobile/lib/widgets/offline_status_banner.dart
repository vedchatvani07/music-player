import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../audio/audio_providers.dart';
import '../core/theme/oled_tokens.dart';

/// Thin monochrome pill/banner displayed on Home, Search, and Library whenever
/// Offline Mode (`manualOfflineMode || autoOfflineMode`) is active.
class OfflineStatusBanner extends ConsumerWidget {
  const OfflineStatusBanner({
    super.key,
    this.margin = EdgeInsets.zero,
    this.compact = false,
  });

  final EdgeInsetsGeometry margin;
  final bool compact;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isOffline = ref.watch(downloadedOnlyModeProvider);
    if (!isOffline) return const SizedBox.shrink();

    final offlineState = ref.watch(offlineModeProvider);
    final manualOverride = ref.watch(downloadedOnlyManualProvider);
    final isManual = (manualOverride ?? offlineState.manualOfflineMode);

    return Padding(
      padding: margin,
      child: Container(
        key: const Key('offline_status_banner'),
        padding: EdgeInsets.symmetric(
          horizontal: compact ? 10 : 12,
          vertical: compact ? 5 : 6,
        ),
        decoration: BoxDecoration(
          color: const Color(0xFF121216),
          borderRadius: BorderRadius.circular(compact ? 999 : 12),
          border: Border.all(
            color: Colors.white.withValues(alpha: 0.14),
            width: 0.75,
          ),
        ),
        child: Row(
          mainAxisSize: compact ? MainAxisSize.min : MainAxisSize.max,
          children: [
            Icon(
              isManual ? Icons.offline_pin_rounded : Icons.cloud_off_rounded,
              size: compact ? 14 : 16,
              color: Colors.white.withValues(alpha: 0.85),
            ),
            SizedBox(width: compact ? 6 : 8),
            Flexible(
              fit: compact ? FlexFit.loose : FlexFit.tight,
              child: Text(
                compact
                    ? (isManual ? 'Offline' : 'No Network')
                    : (isManual
                          ? 'Offline Mode · Showing Downloads'
                          : 'Offline · Showing Downloads'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: OledTokens.microLabel.copyWith(
                  fontSize: compact ? 11 : null,
                  color: Colors.white.withValues(alpha: 0.90),
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            if (isManual && !compact)
              GestureDetector(
                key: const Key('offline_go_online_button'),
                behavior: HitTestBehavior.opaque,
                onTap: () {
                  HapticFeedback.selectionClick();
                  ref.read(downloadedOnlyManualProvider.notifier).state = null;
                  unawaited(
                    ref
                        .read(offlineModeProvider.notifier)
                        .setManualOffline(false),
                  );
                },
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.10),
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(
                      color: Colors.white.withValues(alpha: 0.18),
                      width: 0.6,
                    ),
                  ),
                  child: const Text(
                    'Go Online',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: Colors.white,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
