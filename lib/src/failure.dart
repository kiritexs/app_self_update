/// Where an update failed.
enum UpdateStage {
  /// The releases couldn't be read (offline, rate limited, an answer that
  /// isn't a release list): not the same as "up to date".
  /// [UpdateFailure.retryAt] says when a rate limit ends.
  check,

  /// The release isn't signed by one of the app's keys.
  signature,

  /// No address gave the file (network, server, a page in place of it).
  download,

  /// The file came in another size than its signed entry says.
  size,

  /// The file's SHA-256 differs from its signed entry.
  sha256,

  /// Installing needs a permission the app doesn't have yet (Android's
  /// "Install unknown apps"); the installer's `openSettings` asks for it.
  permission,

  /// This install can't be updated by the app itself (a store, a package
  /// manager, a folder it can't write); notify instead.
  unsupported,

  /// The installer couldn't start, or the file changed since its check.
  install,

  /// The disk is full.
  space,

  /// The app stopped it.
  cancelled,
}

/// An update that didn't happen: where ([stage]), why ([reason], the
/// package's own short words, fit for a log or a report), and for a
/// download, which [host] and [httpStatus] when known.
class UpdateFailure implements Exception {
  /// A failure at [stage].
  const UpdateFailure(
    this.stage,
    this.reason, {
    this.host,
    this.httpStatus,
    this.retryAt,
  });

  /// Where it failed.
  final UpdateStage stage;

  /// Why, in a few words.
  final String reason;

  /// The host of the address that failed, for a download.
  final String? host;

  /// The HTTP status that failed it, when one did.
  final int? httpStatus;

  /// For a rate limit, when asking again may work; until then the source
  /// sends nothing.
  final DateTime? retryAt;

  @override
  String toString() =>
      'UpdateFailure(${stage.name}: $reason'
      '${host == null ? '' : ', $host'}'
      '${httpStatus == null ? '' : ', HTTP $httpStatus'}'
      '${retryAt == null ? '' : ', retry at ${retryAt!.toIso8601String()}'})';
}
