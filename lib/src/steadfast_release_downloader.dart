import 'package:steadfast_downloader/steadfast_downloader.dart';

import 'release_downloader.dart';

/// [ReleaseDownloader] on `steadfast_downloader`: the file streams into
/// `<path>.part`, resumes with HTTP Range after any interruption, tries the
/// mirrors in order, and takes its name only when whole, of the right size
/// and hash. GitHub's stable `browser_download_url` is requested again on
/// every attempt and its redirect followed, so a signed asset address that
/// expired mid-download needs nothing more.
class SteadfastReleaseDownloader implements ReleaseDownloader {
  /// The downloader; pass [downloader] for your own settings (a proxy
  /// through `clientFactory`, a log).
  SteadfastReleaseDownloader({StreamingDownloader? downloader})
    : _downloader = downloader ?? StreamingDownloader();

  final StreamingDownloader _downloader;

  @override
  Future<DownloadAttempt> download({
    required Uri url,
    required String path,
    required int expectedSize,
    required String expectedSha256,
    List<Uri> mirrors = const [],
    void Function(int got, int total)? onProgress,
  }) async {
    final result = await _downloader.run(
      taskId: path,
      url: url.toString(),
      mirrors: [for (final mirror in mirrors) mirror.toString()],
      absFilePath: path,
      headers: const {},
      onProgress: onProgress ?? (_, _) {},
      expectedSize: expectedSize,
      expectedSha256: expectedSha256,
    );
    return switch (result.outcome) {
      DownloadOutcome.completed => const DownloadAttempt(DownloadEnd.completed),
      DownloadOutcome.diskFull => DownloadAttempt(
        DownloadEnd.diskFull,
        error: result.error,
      ),
      DownloadOutcome.cancelled => const DownloadAttempt(DownloadEnd.cancelled),
      _ when result.error is ChecksumMismatch => DownloadAttempt(
        DownloadEnd.hashMismatch,
        error: result.error,
      ),
      _ when result.error is SizeMismatch => DownloadAttempt(
        DownloadEnd.sizeMismatch,
        error: result.error,
      ),
      DownloadOutcome.failed ||
      DownloadOutcome.needsFreshLink ||
      DownloadOutcome.interrupted => DownloadAttempt(
        DownloadEnd.failed,
        error: result.error ?? result.outcome.name,
      ),
    };
  }

  @override
  Future<void> cancelAll() => _downloader.cancelAll();
}
