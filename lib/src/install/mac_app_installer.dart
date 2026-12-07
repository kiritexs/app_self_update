/// macOS: the app's `.app`, replaced by the one in a release `.dmg`.
library;

import 'dart:io';

import 'package:path/path.dart' as p;

import '../failure.dart';
import '../file_check.dart';
import '../model.dart';
import 'install_kind.dart';
import 'swap_helper.dart';
import 'update_installer.dart';

/// Runs a command and returns its result (for tests: fake tools).
typedef RunCommand =
    Future<ProcessResult> Function(String executable, List<String> arguments);

/// macOS: the `.app` is replaced by the one in the release's `.dmg`.
///
/// Works without a paid Developer ID: a file the app downloads itself
/// carries no quarantine, so Gatekeeper lets an ad-hoc signed app swapped
/// in open without a word. While the app still runs, the image is mounted
/// (never shown in Finder), the `.app` named like the running one is
/// checked (the same `CFBundleIdentifier`) and copied beside the running
/// one (`.<Name>.app.new`) with `ditto`, its signature verified with
/// `codesign --verify --deep --strict`, and the image detached. Once the
/// app has quit, a helper swaps the bundles, puts the old one back if that
/// fails, and reopens the app with `open` ([InstallMode.now]). The old
/// bundle stays as `.<Name>.app.old` until the new version's first
/// [confirmStarted].
///
/// Ready only for an `.app` in a folder this user can write, owned by this
/// user: never one run from a disk image, translocated, sandboxed (App
/// Sandbox can't replace itself) or from the Mac App Store.
///
/// Without a stable signing identity, macOS treats each update as a new app
/// for its privacy permissions: the person may be asked again.
class MacAppInstaller implements UpdateInstaller {
  /// An installer that ends the app with [quit] (its own shutdown).
  MacAppInstaller({
    required this.quit,
    String? executable,
    Map<String, String>? environment,
    InstallKind? installKind,
    RunCommand? run,
    StartHelper? start,
    int? processId,
  }) : _exe = executable,
       _env = environment,
       _kind = installKind,
       _run = run ?? Process.run,
       _start = start,
       _pid = processId;

  /// Ends the app through its own shutdown.
  final Future<void> Function() quit;

  final String? _exe;
  final Map<String, String>? _env;
  final InstallKind? _kind;
  final RunCommand _run;
  final StartHelper? _start;
  final int? _pid;

  String get _executable => _exe ?? Platform.resolvedExecutable;

  /// The running `.app`, or null when the app doesn't run from one.
  String? get appBundle {
    var dir = p.posix.dirname(_executable);
    while (dir != p.posix.dirname(dir)) {
      if (dir.endsWith('.app')) return dir;
      dir = p.posix.dirname(dir);
    }
    return null;
  }

  @override
  Future<InstallReadiness> readiness() async {
    final app = appBundle;
    if (app == null) return const InstallUnsupported('not run from an .app');
    if (app.startsWith('/Volumes/')) {
      return const InstallUnsupported(
        'run from a disk image: move it to Applications first',
      );
    }
    final env = _env ?? Platform.environment;
    if ((env['APP_SANDBOX_CONTAINER_ID'] ?? '').isNotEmpty) {
      return const InstallUnsupported('App Sandbox is on');
    }
    final kind = _kind ?? detectInstallKind(executable: _executable);
    switch (kind) {
      case InstallKind.portable:
        break;
      case InstallKind.translocated:
        return const InstallUnsupported(
          'run from a read-only place: move it to Applications first',
        );
      case InstallKind.packaged:
        return const InstallUnsupported('from the Mac App Store');
      default:
        return const InstallUnsupported("the app's folder can't be written");
    }
    if (!await _ownedByMe(app)) {
      return const InstallUnsupported('owned by another user');
    }
    return const InstallReady();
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
    final app = appBundle!;
    // Asked twice (now, then again from the app's own quit): one swap.
    if (swapStarted(app)) return _quitFor(mode);
    final staged = stagedPathFor(app);
    try {
      await _clear(app);
      await _stageFromImage(file, app, staged);
    } catch (e) {
      try {
        await _clear(app);
      } catch (_) {
        // Left for the next try, which clears it first.
      }
      throw UpdateFailure(
        UpdateStage.install,
        e is _Refused ? e.reason : "couldn't stage: $e",
      );
    }
    try {
      await startSwap(
        folder: file.parent,
        pid: _pid ?? pid,
        target: app,
        staged: staged,
        reopen: mode == InstallMode.now ? ['/usr/bin/open', app] : const [],
        start: _start,
      );
    } catch (e) {
      throw UpdateFailure(UpdateStage.install, "couldn't start: $e");
    }
    return _quitFor(mode);
  }

  Future<InstallStart> _quitFor(InstallMode mode) async {
    if (mode == InstallMode.onQuit) return InstallStart.started;
    try {
      await quit();
    } catch (_) {
      // The helper already waits for the app to end.
    }
    return InstallStart.quitting;
  }

  @override
  Future<bool> reopenPending() async => false;

  @override
  Stream<InstallResult> get results => const Stream.empty();

  /// The new version runs: the old bundle goes.
  @override
  Future<void> confirmStarted() async {
    final app = appBundle;
    if (app == null) return;
    // This version is the one that asked for the swap: nothing is in
    // flight, so the old bundle goes.
    forgetSwap(app);
    await _clear(app);
  }

  Future<void> _clear(String app) async {
    if (swapStarted(app)) return;
    await removeLeftover(app, oldPathFor(app));
    await removeLeftover(app, stagedPathFor(app));
    await removeStaleLock(app);
  }

  Future<void> _stageFromImage(File dmg, String app, String staged) async {
    final mount = p.join(
      dmg.parent.path,
      'mount-${DateTime.now().microsecondsSinceEpoch}',
    );
    await Directory(mount).create(recursive: true);
    var attached = false;
    try {
      await _must('/usr/bin/hdiutil', [
        'attach',
        '-nobrowse',
        '-readonly',
        '-noautoopen',
        '-mountpoint',
        mount,
        dmg.path,
      ], 'not a disk image');
      attached = true;
      final name = p.posix.basename(app);
      final candidate = p.join(mount, name);
      if (await FileSystemEntity.type(candidate, followLinks: false) !=
          FileSystemEntityType.directory) {
        throw _Refused('no $name in the disk image');
      }
      final want = await _identifier(app);
      final got = await _identifier(candidate);
      if (want == null || got != want) {
        throw _Refused('another app in the disk image (${got ?? 'no id'})');
      }
      // --noqtn: our own signed and checked download, never a quarantined
      // copy (a quarantined, non-notarized app wouldn't open).
      await _must('/usr/bin/ditto', [
        '--noqtn',
        candidate,
        staged,
      ], "couldn't copy the app");
      await _must('/usr/bin/codesign', [
        '--verify',
        '--deep',
        '--strict',
        staged,
      ], 'its signature is broken');
    } finally {
      if (attached) {
        await _run('/usr/bin/hdiutil', ['detach', '-force', mount]);
      }
      try {
        await Directory(mount).delete();
      } catch (_) {
        // Still mounted or not empty: left for the person, never forced.
      }
    }
  }

  Future<String?> _identifier(String app) async {
    final ProcessResult result;
    try {
      result = await _run('/usr/libexec/PlistBuddy', [
        '-c',
        'Print :CFBundleIdentifier',
        p.join(app, 'Contents', 'Info.plist'),
      ]);
    } on ProcessException {
      return null;
    }
    if (result.exitCode != 0) return null;
    final id = '${result.stdout}'.trim();
    return id.isEmpty ? null : id;
  }

  Future<bool> _ownedByMe(String app) async {
    try {
      final owner = await _run('/usr/bin/stat', ['-f', '%u', app]);
      final me = await _run('/usr/bin/id', ['-u']);
      if (owner.exitCode != 0 || me.exitCode != 0) return false;
      return '${owner.stdout}'.trim() == '${me.stdout}'.trim();
    } on ProcessException {
      return false;
    }
  }

  Future<void> _must(String tool, List<String> args, String reason) async {
    final ProcessResult result;
    try {
      result = await _run(tool, args);
    } on ProcessException catch (e) {
      throw _Refused('$reason (${e.message})');
    }
    if (result.exitCode != 0) {
      final detail = '${result.stderr}'.trim();
      throw _Refused(detail.isEmpty ? reason : '$reason: $detail');
    }
  }
}

class _Refused implements Exception {
  const _Refused(this.reason);

  final String reason;
}
