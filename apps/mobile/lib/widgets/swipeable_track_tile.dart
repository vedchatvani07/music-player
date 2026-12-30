import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

/// Non-destructive monochrome horizontal swipe wrapper for standard track rows:
/// - Swipe right (>= 24% width): reveals Play Next & calls [onPlayNext]
/// - Swipe left (>= 24% width): reveals Add to Queue & calls [onEnqueue]
/// - Always springs cleanly back to 0 without deleting the row.
class SwipeableTrackTile extends StatefulWidget {
  const SwipeableTrackTile({
    super.key,
    required this.child,
    this.onPlayNext,
    this.onEnqueue,
    this.enabled = true,
  });

  final Widget child;
  final VoidCallback? onPlayNext;
  final VoidCallback? onEnqueue;
  final bool enabled;

  @override
  State<SwipeableTrackTile> createState() => _SwipeableTrackTileState();
}

class _SwipeableTrackTileState extends State<SwipeableTrackTile>
    with SingleTickerProviderStateMixin {
  static const double _maxExtentPx = 88.0;
  static const double _softResistanceStartPx = 48.0;

  late final AnimationController _springCtrl = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 220),
  )..addListener(() {
      if (!mounted) return;
      setState(() {
        _dragOffset = _springStart * (1.0 - Curves.easeOutCubic.transform(_springCtrl.value));
      });
    });

  double _rawDragOffset = 0.0;
  double _dragOffset = 0.0;
  double _springStart = 0.0;
  bool _actionFiredInGesture = false;

  @override
  void dispose() {
    _springCtrl.dispose();
    super.dispose();
  }

  double _applyRubberBand(double nextRaw) {
    final absVal = nextRaw.abs();
    final sign = nextRaw < 0 ? -1.0 : 1.0;
    if (absVal <= _softResistanceStartPx) {
      return nextRaw;
    }
    final extra = absVal - _softResistanceStartPx;
    final damped = _softResistanceStartPx + (extra * 0.45);
    return sign * math.min(damped, _maxExtentPx);
  }

  void _springBack() {
    _rawDragOffset = 0.0;
    _springStart = _dragOffset;
    if (_springStart.abs() < 0.5) {
      setState(() => _dragOffset = 0.0);
      return;
    }
    _springCtrl.forward(from: 0.0);
  }

  void _onDragStart(DragStartDetails details) {
    if (!widget.enabled) return;
    _springCtrl.stop();
    _rawDragOffset = 0.0;
    _actionFiredInGesture = false;
  }

  void _onDragUpdate(DragUpdateDetails details) {
    if (!widget.enabled) return;
    final delta = details.primaryDelta ?? 0.0;
    if (delta == 0.0) return;
    _rawDragOffset += delta;
    if (_rawDragOffset > 0 && widget.onPlayNext == null) _rawDragOffset = 0.0;
    if (_rawDragOffset < 0 && widget.onEnqueue == null) _rawDragOffset = 0.0;
    setState(() {
      _dragOffset = _applyRubberBand(_rawDragOffset);
    });
  }

  void _onDragEnd(DragEndDetails details, double tileWidth) {
    if (!widget.enabled) return;
    final threshold = math.min(84.0, math.max(48.0, tileWidth * 0.24));
    final committedRight =
        _rawDragOffset >= threshold && widget.onPlayNext != null;
    final committedLeft =
        _rawDragOffset <= -threshold && widget.onEnqueue != null;

    if (!_actionFiredInGesture) {
      if (committedRight) {
        _actionFiredInGesture = true;
        unawaited(HapticFeedback.mediumImpact());
        widget.onPlayNext!();
      } else if (committedLeft) {
        _actionFiredInGesture = true;
        unawaited(HapticFeedback.lightImpact());
        widget.onEnqueue!();
      }
    }
    _springBack();
  }

  void _onDragCancel() {
    _springBack();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.enabled ||
        (widget.onPlayNext == null && widget.onEnqueue == null)) {
      return widget.child;
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth.isFinite
            ? constraints.maxWidth
            : MediaQuery.sizeOf(context).width;
        final threshold = math.min(84.0, math.max(48.0, width * 0.24));
        final progress = (_rawDragOffset.abs() / threshold).clamp(0.0, 1.0);
        final isRight = _dragOffset > 0;
        final isRevealing = _dragOffset.abs() > 1.0;

        return GestureDetector(
          behavior: HitTestBehavior.translucent,
          onHorizontalDragStart: _onDragStart,
          onHorizontalDragUpdate: _onDragUpdate,
          onHorizontalDragEnd: (details) => _onDragEnd(details, width),
          onHorizontalDragCancel: _onDragCancel,
          child: Stack(
            alignment: Alignment.center,
            children: [
              if (isRevealing)
                Positioned.fill(
                  child: Container(
                    decoration: BoxDecoration(
                      color: const Color(0xFF141418),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: Colors.white.withValues(
                          alpha: 0.08 + progress * 0.14,
                        ),
                        width: 0.6,
                      ),
                    ),
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Align(
                      alignment: isRight
                          ? Alignment.centerLeft
                          : Alignment.centerRight,
                      child: Opacity(
                        opacity: (0.35 + progress * 0.65).clamp(0.0, 1.0),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (!isRight) ...[
                              Text(
                                'Add to Queue',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w600,
                                  color: Colors.white.withValues(alpha: 0.92),
                                ),
                              ),
                              const SizedBox(width: 6),
                            ],
                            Icon(
                              isRight
                                  ? Icons.playlist_play_rounded
                                  : Icons.add_to_queue_rounded,
                              size: 20,
                              color: Colors.white,
                            ),
                            if (isRight) ...[
                              const SizedBox(width: 6),
                              Text(
                                'Play Next',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w600,
                                  color: Colors.white.withValues(alpha: 0.92),
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              Transform.translate(
                offset: Offset(_dragOffset, 0),
                child: widget.child,
              ),
            ],
          ),
        );
      },
    );
  }
}
