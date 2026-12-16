import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

/// Compact 3-bar equalizer indicator that animates softly only when
/// [isPlaying] is true and pauses cleanly otherwise.
class MiniEqualizer extends StatefulWidget {
  const MiniEqualizer({
    super.key,
    required this.isPlaying,
    this.color = Colors.white,
    this.size = 14,
  });

  final bool isPlaying;
  final Color color;
  final double size;

  @override
  State<MiniEqualizer> createState() => _MiniEqualizerState();
}

class _MiniEqualizerState extends State<MiniEqualizer>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 900),
    );
    if (widget.isPlaying) {
      _controller.repeat();
    }
  }

  @override
  void didUpdateWidget(covariant MiniEqualizer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isPlaying && !_controller.isAnimating) {
      _controller.repeat();
    } else if (!widget.isPlaying && _controller.isAnimating) {
      _controller.stop();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: SizedBox(
        width: widget.size,
        height: widget.size,
        child: AnimatedBuilder(
          animation: _controller,
          builder: (context, _) {
            final t = _controller.value * 2 * math.pi;
            final heights = widget.isPlaying
                ? [
                    0.35 + 0.65 * (0.5 + 0.5 * math.sin(t)),
                    0.35 + 0.65 * (0.5 + 0.5 * math.sin(t + 2.1)),
                    0.35 + 0.65 * (0.5 + 0.5 * math.sin(t + 4.2)),
                  ]
                : const [0.45, 0.78, 0.38];

            return Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                for (final h in heights)
                  Container(
                    width: (widget.size / 5).clamp(2.0, 4.0),
                    height: (widget.size * h).clamp(3.0, widget.size),
                    decoration: BoxDecoration(
                      color: widget.color,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }
}
