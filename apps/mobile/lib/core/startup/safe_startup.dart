import 'dart:async';

/// Runs one startup step with a hard timeout and safe fallback.
/// Never throws, so a stuck platform channel or plugin cannot block `runApp`.
Future<T> guardedStartupStep<T>(
  String label,
  Future<T> Function() step, {
  required T fallback,
  Duration timeout = const Duration(seconds: 5),
}) async {
  try {
    return await step().timeout(timeout);
  } catch (_) {
    return fallback;
  }
}

/// Single-flight guard so engine re-attachment or headless starts cannot
/// initialize the same singleton twice. A failed run resets the guard.
class SingleFlightGuard<T> {
  Future<T>? _inFlight;
  bool get isRunning => _inFlight != null;

  Future<T> run(
    Future<T> Function() action, {
    Duration timeout = const Duration(seconds: 5),
  }) {
    final existing = _inFlight;
    if (existing != null) return existing;
    final future = action().timeout(timeout);
    _inFlight = future;
    future.then<void>(
      (_) {},
      onError: (Object _) {
        if (identical(_inFlight, future)) _inFlight = null;
      },
    );
    return future;
  }

  void reset() {
    _inFlight = null;
  }
}
