/// Compile-time identity of this build. BaoCode Pro is the fork's own
/// side-by-side install; the upstream build (no define) stays BaoCode.
abstract final class BuildFlavor {
  static const pro = bool.fromEnvironment('BAOCODE_PRO');

  static const appName = pro ? 'BaoCode Pro' : 'BaoCode';
}
