import 'dart:io';

import '../failure.dart';
import '../file_check.dart';
import '../model.dart';
import 'install_kind.dart';
import 'update_installer.dart';

/// Hands the checked file to the person: the system opens it (Windows runs
/// the installer with its own screens, macOS mounts the `.dmg`, Linux opens
/// its folder). The fallback on every desktop, and the installer until a
/// platform has its own.
///
/// Not ready for an app a store, sandbox or package manager owns: there the
/// app should only notify.
class ManualInstaller implements UpdateInstaller {
  /// A manual installer; [os], [installKind] and [start] are for tests.
  ManualInstaller({String? os, InstallKind? installKind, StartDetached? start})
    : _os = os ?? Platform.operatingSystem,
      _kind = installKind,
      _start = start ?? _startDetached;

  final String _os;
  final InstallKind? _kind;
  final StartDetached _start;

  @override
  Future<InstallReadiness> readiness() async {
    if (_os != 'windows' && _os != 'macos' && _os != 'linux') {
      return const InstallUnsupported('no installer on this system yet');
    }
    return switch (_kind ?? detectInstallKind(os: _os)) {
      InstallKind.perUser ||
      InstallKind.perMachine ||
      InstallKind.portable ||
      InstallKind.appImage => const InstallReady(),
      InstallKind.packaged => const InstallUnsupported(
        'managed by a store or sandbox',
      ),
      InstallKind.system => const InstallUnsupported(
        'managed by the package manager',
      ),
      InstallKind.translocated => const InstallUnsupported(
        'run from a read-only place: move it to Applications first',
      ),
      // When unsure, notify: never hand over a file that may not apply.
      InstallKind.unknown => const InstallUnsupported(
        "can't tell how it was installed",
      ),
    };
  }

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
    if (!await fileMatches(file, sha256: entry.sha256, size: entry.size)) {
      throw const UpdateFailure(
        UpdateStage.install,
        'changed since it was checked',
      );
    }
    // A tarball or zip can't be "opened" into place: show its folder.
    final target = _os == 'linux' ? file.parent.path : file.path;
    await open(target);
    return InstallStart.handedToPerson;
  }

  /// Opens [target] (a file, a folder or a web address) with the system's
  /// own handler.
  Future<void> open(String target) async {
    final (executable, arguments) = switch (_os) {
      'windows' => ('explorer', [target]),
      'macos' => ('open', [target]),
      _ => ('xdg-open', [target]),
    };
    try {
      await _start(executable, arguments);
    } catch (e) {
      throw UpdateFailure(UpdateStage.install, "couldn't open it: $e");
    }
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
