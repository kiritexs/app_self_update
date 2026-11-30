/// The download step, behind an interface so the core needs no Flutter.
library;

/// How a download ended.
enum DownloadEnd {
  /// The whole file is at its path, its size and hash checked.
  completed,

  /// No address gave it (a network error, a refusal, a page instead).
  failed,

  /// The file isn't the expected size; refused before it was kept.
  sizeMismatch,

  /// The file came whole but its SHA-256 differs, even after one try from
  /// nothing; it was deleted.
  hashMismatch,

  /// The disk is full.
  diskFull,

  /// It was stopped.
  cancelled,
}

/// A download's end, with the error when there was one.
class DownloadAttempt {
  /// A download that ended as [end].
  const DownloadAttempt(this.end, {this.error});

  /// How it ended.
  final DownloadEnd end;

  /// What failed it, for the log.
  final Object? error;
}

/// Downloads one file to a path: resuming a partial left there, trying
/// [download]'s mirrors in order, refusing a file of another size before it
/// is written, and checking its SHA-256 before it takes its name.
/// `SteadfastReleaseDownloader` (in
/// `package:app_self_update/app_self_update.dart`) is the default.
abstract interface class ReleaseDownloader {
  /// Downloads [url] (then each of [mirrors]) to [path].
  Future<DownloadAttempt> download({
    required Uri url,
    required String path,
    required int expectedSize,
    required String expectedSha256,
    List<Uri> mirrors = const [],
    void Function(int got, int total)? onProgress,
  });

  /// Stops every download, keeping what's on disk (the app's quit).
  Future<void> cancelAll();
}
