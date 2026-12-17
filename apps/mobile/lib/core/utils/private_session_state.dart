/// Process-scoped Private Session flag (always defaults to `false` on cold launch).
abstract final class PrivateSessionGuard {
  static bool _isActive = false;

  static bool get isActive => _isActive;

  static void setActive(bool enabled) {
    _isActive = enabled;
  }
}
