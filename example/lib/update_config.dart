/// Where updates come from, baked in at build time:
/// `flutter build windows --dart-define-from-file=update_config.json`.
class UpdateConfig {
  const UpdateConfig._();

  /// The repository's owner on GitHub.
  static const owner = String.fromEnvironment('GITHUB_OWNER');

  /// The repository whose releases carry the installer.
  static const repo = String.fromEnvironment('GITHUB_REPO');

  /// The app id in each release's signed message.
  static const appId = String.fromEnvironment(
    'APP_ID',
    defaultValue: 'self_update_example',
  );

  /// The trusted public keys, base64, comma-separated (main, backup).
  static const _publicKeys = String.fromEnvironment('PUBLIC_KEYS');

  /// The public keys as a list.
  static List<String> get publicKeys => [
    for (final key in _publicKeys.split(','))
      if (key.trim().isNotEmpty) key.trim(),
  ];

  /// The installer's file-name pattern on each release.
  static const installerPattern = String.fromEnvironment(
    'INSTALLER_PATTERN',
    defaultValue: 'SelfUpdateExample-Setup-*.exe',
  );

  /// Whether the build was given a repository and a key.
  static bool get isSet =>
      owner.isNotEmpty && repo.isNotEmpty && publicKeys.isNotEmpty;
}
