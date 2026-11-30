/// A release and the files it offers, one per target.
library;

/// One file of a release, for one target (`windows-x64`,
/// `macos-universal`, `linux-x64`, …).
class UpdateFile {
  /// A file for [target].
  const UpdateFile({
    required this.target,
    required this.name,
    required this.url,
    required this.sha256,
    required this.size,
    this.mirrors = const [],
    this.signature,
  });

  /// The full target it runs on, which its signature also covers, so a
  /// signature can't be moved onto another target's file.
  final String target;

  /// Its file name (`MyApp-Setup-1.3.0.exe`).
  final String name;

  /// Where it is downloaded from first.
  final Uri url;

  /// Other https addresses of the same file, tried in order after [url].
  /// Unsigned: the size and hash decide.
  final List<Uri> mirrors;

  /// Its SHA-256, 64 lowercase hex characters.
  final String sha256;

  /// Its exact size in bytes.
  final int size;

  /// Its Ed25519 signature (64 bytes), when the release is signed.
  final List<int>? signature;

  /// [url], then each mirror.
  List<Uri> get addresses => [url, ...mirrors];
}

/// A release: its version and its files by target.
class UpdateRelease {
  /// A release at [version].
  const UpdateRelease({
    required this.version,
    required this.files,
    this.page,
    this.notes,
    this.prerelease = false,
  });

  /// Its dotted version (`1.3.0`).
  final String version;

  /// Its files, by target.
  final Map<String, UpdateFile> files;

  /// Its page, for a person who installs by hand.
  final Uri? page;

  /// Its release notes, as written (without `remote_update_gate`'s hidden
  /// update marker). Forced updates aren't this package's: see that
  /// package.
  final String? notes;

  /// Whether it is a pre-release.
  final bool prerelease;

  /// The first of [targets] (in the app's order of preference) this
  /// release has a file for, or null.
  UpdateFile? fileFor(List<String> targets) {
    for (final target in targets) {
      final file = files[target];
      if (file != null) return file;
    }
    return null;
  }
}
