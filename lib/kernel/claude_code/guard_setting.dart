/// Whether the resident guard is enabled. Kept out of main.dart so an
/// upstream sync only has to merge one setting read there.
abstract final class GuardSetting {
  /// Written as `false` when off; on, the key is left out (default on).
  static const settingKey = 'guard.enabled';
  static const off = false;

  /// On unless explicitly set to false.
  static bool enabled(Object? setting) => setting != false;
}
