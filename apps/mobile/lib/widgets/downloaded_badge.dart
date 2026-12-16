import 'package:material_ui/material_ui.dart';

import '../core/theme/oled_tokens.dart';

/// Clean consumer badge indicating a track is saved offline on the device.
class DownloadedBadge extends StatelessWidget {
  const DownloadedBadge({
    super.key,
    this.size = 13.5,
    this.showLabel = false,
  });

  final double size;
  final bool showLabel;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: 'Downloaded',
      child: showLabel
          ? Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                color: OledTokens.statusSuccess.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(OledTokens.radiusPill),
                border: Border.all(
                  color: OledTokens.statusSuccess.withValues(alpha: 0.35),
                  width: 0.6,
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.offline_pin_rounded,
                    size: size,
                    color: OledTokens.statusSuccess,
                  ),
                  const SizedBox(width: 3),
                  const Text(
                    'Downloaded',
                    style: TextStyle(
                      fontSize: 9.5,
                      fontWeight: FontWeight.w700,
                      color: OledTokens.statusSuccess,
                      letterSpacing: 0.2,
                    ),
                  ),
                ],
              ),
            )
          : Icon(
              Icons.offline_pin_rounded,
              size: size,
              color: OledTokens.statusSuccess,
            ),
    );
  }
}
