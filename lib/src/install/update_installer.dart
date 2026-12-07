/// Installing a fetched update: one interface for every platform.
library;

import 'dart:io';

import '../model.dart';

/// Whether an installer can install now.
sealed class InstallReadiness {
  const InstallReadiness();

  /// Whether it can install now.
  bool get isReady => this is InstallReady;
}

/// It can install now.
final class InstallReady extends InstallReadiness {
  /// Ready.
  const InstallReady();
}

/// It needs a permission first (Android's "Install unknown apps");
/// `UpdateInstaller.openSettings` opens the setting.
final class InstallNeedsPermission extends InstallReadiness {
  /// Needs a permission.
  const InstallNeedsPermission();
}

/// This install can't be updated by the app itself: a store, a package
/// manager or a folder it can't write owns it, or it can't tell. Notify
/// instead (`remote_update_gate`, or the app's own notice).
final class InstallUnsupported extends InstallReadiness {
  /// Unsupported, and why ([reason], for logs).
  const InstallUnsupported(this.reason);

  /// Why, in a few words.
  final String reason;
}

/// When an install happens.
enum InstallMode {
  /// The person asked: install, quit the app, and reopen it.
  now,

  /// The app is quitting anyway: install, and don't reopen it.
  onQuit,
}

/// How far an install got when `UpdateInstaller.install` returned.
enum InstallStart {
  /// The installer started and the app is quitting through its own
  /// shutdown; the installer reopens it.
  quitting,

  /// The installer started; the app was quitting anyway ([InstallMode.onQuit]),
  /// or the system installs without asking (Android 12+).
  started,

  /// The system's own box is up, waiting for the person (older Android);
  /// `UpdateInstaller.reopenPending` shows it again.
  waitingForPerson,

  /// The file or release page was opened for the person to install by hand.
  handedToPerson,
}

/// How an install that reports back ended.
enum InstallOutcome {
  /// The new version is installed.
  installed,

  /// Android wants its own box tapped (older Android, or a phone that asks
  /// anyway); `UpdateInstaller.reopenPending` opens it, then the person's
  /// answer comes.
  waitingForPerson,

  /// The person cancelled it.
  cancelled,

  /// It failed.
  failed,
}

/// An install's end, for installers that report back (Android).
class InstallResult {
  /// An install that ended as [outcome].
  const InstallResult(this.outcome, {this.reason});

  /// How it ended.
  final InstallOutcome outcome;

  /// Why, for a failure (for logs).
  final String? reason;
}

/// Starts a process that outlives the app.
typedef StartDetached =
    Future<void> Function(String executable, List<String> arguments);

/// One platform's way of installing a fetched, checked file.
abstract interface class UpdateInstaller {
  /// Whether it can install now.
  Future<InstallReadiness> readiness();

  /// Opens the system setting a [InstallNeedsPermission] needs; false when
  /// there is nothing to open.
  Future<bool> openSettings();

  /// Installs [file], the checked download of [entry]. Its size and hash
  /// are checked once more first (it may have waited in the folder).
  /// Throws `UpdateFailure` (stage `install`, `unsupported` or
  /// `permission`) when it can't start.
  Future<InstallStart> install(
    File file,
    UpdateFile entry, {
    InstallMode mode = InstallMode.now,
  });

  /// Shows a waiting system box again ([InstallStart.waitingForPerson]);
  /// false when nothing is waiting.
  Future<bool> reopenPending();

  /// How installs that report back end (Android). Empty where installing
  /// ends the app: the next start's check tells instead.
  Stream<InstallResult> get results;

  /// Called at the next start once the new version runs (the health mark):
  /// an installer that kept the old copy removes it. A no-op otherwise.
  Future<void> confirmStarted();
}
