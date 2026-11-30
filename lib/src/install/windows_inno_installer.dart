import 'dart:io';

import '../failure.dart';
import '../file_check.dart';
import '../model.dart';
import 'install_kind.dart';
import 'update_installer.dart';

/// Windows: an Inno Setup installer, run silently and per-user.
///
/// The app's `.iss` must install per-user (`PrivilegesRequired=lowest`),
/// wait for the app to close, and reopen it after a silent update unless
/// told not to: the README's "Inno Setup" section has a template.
///
/// Ready only for an app installed per-user ([InstallKind.perUser]): one in
/// Program Files would need an administrator, an MSIX is the store's, and a
/// copy run from a build folder isn't installed at all.
class WindowsInnoInstaller implements UpdateInstaller {
  /// An installer that ends the app with [quit]: its own save-before-exit
  /// shutdown, never `dart:io`'s `exit()` from a Flutter desktop app.
  WindowsInnoInstaller({
    required this.quit,
    this.switches = defaultSwitches,
    this.extraSwitches = const [],
    this.unattendedSwitches = const [],
    InstallKind? installKind,
    StartDetached? start,
  }) : _kind = installKind,
       _start = start ?? _startDetached;

  /// Inno Setup's silent switches.
  static const defaultSwitches = [
    '/VERYSILENT',
    '/SUPPRESSMSGBOXES',
    '/NORESTART',
  ];

  /// Ends the app through its own shutdown.
  final Future<void> Function() quit;

  /// The silent switches ([defaultSwitches] unless replaced).
  final List<String> switches;

  /// The app's own switches, always passed (`/UPDATE`, say).
  final List<String> extraSwitches;

  /// Switches passed only for [InstallMode.onQuit] (`/NORELAUNCH`, say).
  final List<String> unattendedSwitches;

  final InstallKind? _kind;
  final StartDetached _start;

  /// The installer's arguments for [mode].
  List<String> switchesFor(InstallMode mode) => [
    ...switches,
    ...extraSwitches,
    if (mode == InstallMode.onQuit) ...unattendedSwitches,
  ];

  @override
  Future<InstallReadiness> readiness() async =>
      switch (_kind ?? detectInstallKind()) {
        InstallKind.perUser => const InstallReady(),
        InstallKind.perMachine => const InstallUnsupported(
          'installed for all users: needs an administrator',
        ),
        InstallKind.packaged => const InstallUnsupported(
          'installed from a store package',
        ),
        _ => const InstallUnsupported('not installed by its installer'),
      };

  @override
  Future<bool> openSettings() async => false;

  @override
  Future<InstallStart> install(
    File file,
    UpdateFile entry, {
    InstallMode mode = InstallMode.now,
  }) async {
    if (await readiness() case InstallUnsupported(:final reason)) {
      throw UpdateFailure(UpdateStage.unsupported, reason);
    }
    // Checked again as it starts: it may have waited in the folder since
    // its download was checked, and Windows runs whatever is there now.
    if (!await fileMatches(file, sha256: entry.sha256, size: entry.size)) {
      throw const UpdateFailure(
        UpdateStage.install,
        'changed since it was checked',
      );
    }
    try {
      await _start(file.path, switchesFor(mode));
    } catch (e) {
      throw UpdateFailure(UpdateStage.install, "couldn't start: $e");
    }
    if (mode == InstallMode.onQuit) return InstallStart.started;
    try {
      await quit();
    } catch (_) {
      // The installer already runs and waits for the app to close: the
      // update goes on. The app's own quit failing is its own to report.
    }
    return InstallStart.quitting;
  }

  @override
  Future<bool> reopenPending() async => false;

  @override
  Stream<InstallResult> get results => const Stream.empty();

  @override
  Future<void> confirmStarted() async {}
}

Future<void> _startDetached(String executable, List<String> arguments) =>
    Process.start(executable, arguments, mode: ProcessStartMode.detached);
