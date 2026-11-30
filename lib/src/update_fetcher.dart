/// Fetches a chosen release file into the app's own folder, trusted and
/// checked: the file checked is the file installed.
library;

import 'dart:io';

import 'package:path/path.dart' as p;

import 'failure.dart';
import 'file_check.dart';
import 'release_downloader.dart';
import 'release_source.dart';
import 'verifier.dart';

/// Fetches an [UpdateChoice]: its signature first ([verifier]), before a
/// byte is downloaded; then one [downloader] call with the signed size,
/// SHA-256 and mirrors; then the size and hash once more before the file is
/// returned (a downloader of the app's own may not check them).
///
/// Failures throw [UpdateFailure] with their [UpdateStage].
class UpdateFetcher {
  /// A fetcher saving into [folder].
  UpdateFetcher({
    required this.downloader,
    required this.verifier,
    required this.folder,
  });

  /// The download step.
  final ReleaseDownloader downloader;

  /// Decides whether a release file is trusted.
  final ReleaseVerifier verifier;

  /// The app's own folder for updates. Not a shared or temporary one: the
  /// file waits there until it is installed.
  final Directory folder;

  /// The trusted, checked file for [choice].
  Future<File> fetch(
    UpdateChoice choice, {
    void Function(int got, int total)? onProgress,
  }) async {
    final file = choice.file;
    if (!await verifier.verify(choice.release, file)) {
      throw const UpdateFailure(
        UpdateStage.signature,
        'not signed by a trusted key',
      );
    }
    await folder.create(recursive: true);
    final done = File(p.join(folder.path, p.basename(file.name)));
    if (await fileMatches(done, sha256: file.sha256, size: file.size)) {
      return done;
    }
    final attempt = await downloader.download(
      url: file.url,
      mirrors: file.mirrors,
      path: done.path,
      expectedSize: file.size,
      expectedSha256: file.sha256,
      onProgress: onProgress,
    );
    switch (attempt.end) {
      case DownloadEnd.completed:
        break;
      case DownloadEnd.hashMismatch:
        throw UpdateFailure(
          UpdateStage.sha256,
          _because('hash differs', attempt.error),
          host: file.url.host,
        );
      case DownloadEnd.sizeMismatch:
        throw UpdateFailure(
          UpdateStage.size,
          _because('size differs', attempt.error),
          host: file.url.host,
        );
      case DownloadEnd.diskFull:
        throw const UpdateFailure(UpdateStage.space, 'not enough storage');
      case DownloadEnd.cancelled:
        throw const UpdateFailure(UpdateStage.cancelled, 'stopped');
      case DownloadEnd.failed:
        throw UpdateFailure(
          UpdateStage.download,
          '${attempt.error ?? 'failed'}',
          host: file.url.host,
        );
    }
    if (!await fileMatches(done, sha256: file.sha256, size: file.size)) {
      final sizeMatches =
          await done.exists() && await done.length() == file.size;
      if (await done.exists()) await done.delete();
      throw UpdateFailure(
        sizeMatches ? UpdateStage.sha256 : UpdateStage.size,
        sizeMatches ? 'hash differs' : 'size differs',
        host: file.url.host,
      );
    }
    return done;
  }
}

// The downloader's detail (expected and actual) helps tell a changed file
// from a stale cache.
String _because(String what, Object? error) =>
    error == null ? what : '$what ($error)';
