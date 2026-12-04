/// The plugin on Windows, Linux and macOS, where its installers are plain
/// Dart: Flutter calls [registerWith] at startup and nothing more is
/// needed. Android's installer is Kotlin (`AndroidApkInstaller`).
abstract final class AppSelfUpdateDartPlugin {
  /// Called by Flutter's plugin registrant; apps don't call it.
  static void registerWith() {}
}
