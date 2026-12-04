/// Linux: a tarball install (the app's own folder, swapped whole) and an
/// AppImage (the file, replaced).
library;

import 'dart:io';

import 'package:path/path.dart' as p;

import '../failure.dart';
import '../file_check.dart';
import '../model.dart';
import 'install_kind.dart';
import 'swap_helper.dart';
import 'tar_bundle.dart';
import 'update_installer.dart';

/// Linux, a tarball install: the app runs from a folder of its own the
/// person can write (`~/.local/share/my_app/app`, say).
///
/// The release file is a `.tar.gz` holding a folder with an executable named
/// like the running one (a Flutter bundle: the executable, `lib/`, `data/`,
/// anything else the app ships beside them). While the app still runs, it
/// is checked and unpacked beside the app's folder (`.<folder>.new`); once
/// the app has quit, a helper swaps the folders, puts the old one back if
/// that fails, and reopens the app ([InstallMode.now]). The old folder stays
/// as `.<folder>.old` until the new version's first [confirmStarted].
///
/// Ready only for [InstallKind.portable] when the folder holding the app's
/// folder can be written, and never for a build folder.
class LinuxFolderInstaller implements UpdateInstaller {
  /// An installer that ends the app with [quit] (its own shutdown).
  LinuxFolderInstaller({
    required this.quit,
    String? executable,
    Map<String, String>? environment,
    InstallKind? installKind,
    bool Function(String directory)? isWritable,
    StartHelper? start,
    MarkExecutable? markExecutable,
    int? processId,
  }) : _exe = executable,
       _env = environment,
       _kind = installKind,
       _writable = isWritable ?? _canWrite,
       _start = start,
       _markExecutable = markExecutable,
       _pid = processId;

  /// Ends the app through its own shutdown.
  final Future<void> Function() quit;

  final String? _exe;
  final Map<String, String>? _env;
  final InstallKind? _kind;
  final bool Function(String) _writable;
  final StartHelper? _start;
  final MarkExecutable? _markExecutable;
  final int? _pid;

  String get _executable => _exe ?? Platform.resolvedExecutable;

  /// The app's folder, the one swapped.
  String get appFolder => p.dirname(_executable);

  /// The file in the app's folder that lists what the last version the
  /// package installed put there (its top-level names): with it, a later
  /// version may drop a file without being refused as a stranger's.
  static const bundleRecordName = '.app_self_update-bundle';

  @override
  Future<InstallReadiness> readiness() async {
    final kind = _kind ?? detectInstallKind(executable: _executable);
    if (kind != InstallKind.portable) {
      return InstallUnsupported('not a folder install (${kind.name})');
    }
    final folder = appFolder;
    if (_isBuildFolder(folder)) {
      return const InstallUnsupported('a build folder, not an install');
    }
    // The whole folder is swapped: it must be the app's own, never a
    // folder the person keeps other things in (an app unpacked straight
    // into Downloads, say).
    if (_isUserFolder(folder, _home)) {
      return const InstallUnsupported("not a folder of the app's own");
    }
    if (!await Directory(p.join(folder, 'lib')).exists() ||
        !await Directory(p.join(folder, 'data', 'flutter_assets')).exists()) {
      return const InstallUnsupported('not a Flutter bundle folder');
    }
    if (!_writable(p.dirname(folder))) {
      return const InstallUnsupported("the app's folder can't be replaced");
    }
    return const InstallReady();
  }

  String? get _home => _env?['HOME'] ?? Platform.environment['HOME'];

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
    final target = appFolder;
    // Asked twice (now, then again from the app's own quit): one swap.
    if (swapStarted(target)) return _quitFor(mode);
    if (!await _startsWith(file, const [0x1f, 0x8b])) {
      throw const UpdateFailure(UpdateStage.install, 'not a .tar.gz');
    }
    if (p.isWithin(target, file.path)) {
      throw const UpdateFailure(
        UpdateStage.unsupported,
        "the updates folder is inside the app's folder",
      );
    }
    final staged = stagedPathFor(target);
    final unpacked = '$staged.unpack';
    try {
      await _clearStaging(target);
      await unpackTarGz(
        file,
        Directory(unpacked),
        markExecutable: _markExecutable,
      );
      final bundle = await _findBundle(unpacked, p.basename(_executable));
      await Directory(bundle).rename(staged);
      await _deleteIfThere(unpacked);
      final exe = File(p.join(staged, p.basename(_executable)));
      if (!await _isExecutable(exe)) {
        await (_markExecutable ?? _chmodX)([exe.path]);
      }
      await _checkNothingElse(target, staged);
    } on TarballRefused catch (e) {
      await _clearStaging(target);
      throw UpdateFailure(UpdateStage.install, e.reason);
    } on UpdateFailure {
      await _clearStaging(target);
      rethrow;
    } catch (e) {
      await _clearStaging(target);
      throw UpdateFailure(UpdateStage.install, "couldn't unpack: $e");
    }
    try {
      await startSwap(
        folder: file.parent,
        pid: _pid ?? pid,
        target: target,
        staged: staged,
        reopen: mode == InstallMode.now ? [_executable] : const [],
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

  // Everything at the top of the app's folder must belong to the app: the
  // new version has it, or the last version the package installed had it
  // (its record). Anything else is the person's, and the swap would move
  // it away: refused. The new version's own list is recorded for next time.
  Future<void> _checkNothingElse(String target, String staged) async {
    Future<Set<String>> names(String dir) async => {
      await for (final entity in Directory(dir).list(followLinks: false))
        p.basename(entity.path),
    }..remove(bundleRecordName);
    final current = await names(target);
    final incoming = await names(staged);
    final record = File(p.join(target, bundleRecordName));
    final recorded = await record.exists()
        ? (await record.readAsLines()).where((l) => l.isNotEmpty).toSet()
        : const <String>{};
    final strangers = current.difference(incoming).difference(recorded);
    if (strangers.isNotEmpty) {
      final shown = (strangers.toList()..sort()).take(3).join(', ');
      throw UpdateFailure(
        UpdateStage.unsupported,
        "the app's folder holds other things too ($shown)",
      );
    }
    await File(
      p.join(staged, bundleRecordName),
    ).writeAsString('${(incoming.toList()..sort()).join('\n')}\n');
  }

  @override
  Future<bool> reopenPending() async => false;

  @override
  Stream<InstallResult> get results => const Stream.empty();

  /// The new version runs: the old folder goes, with anything left staged.
  @override
  Future<void> confirmStarted() {
    // This version is the one that asked for the swap: nothing is in
    // flight, so the old folder goes.
    forgetSwap(appFolder);
    return _clearStaging(appFolder);
  }

  Future<void> _clearStaging(String target) async {
    if (swapStarted(target)) return;
    await removeLeftover(target, oldPathFor(target));
    await removeLeftover(target, stagedPathFor(target));
    await removeStaleLock(target);
    await _deleteIfThere('${stagedPathFor(target)}.unpack');
  }

  // The folder in [root] holding an executable named [name]: the shallowest
  // one (a tarball has a top folder, or none).
  static Future<String> _findBundle(String root, String name) async {
    final found = <String>[];
    await for (final entity in Directory(
      root,
    ).list(recursive: true, followLinks: false)) {
      if (entity is File && p.basename(entity.path) == name) {
        found.add(p.dirname(entity.path));
      }
    }
    if (found.isEmpty) {
      throw TarballRefused('no "$name" in the tarball');
    }
    int depth(String dir) => p.split(p.relative(dir, from: root)).length;
    found.sort((a, b) => depth(a).compareTo(depth(b)));
    if (found.length > 1 && depth(found[0]) == depth(found[1])) {
      throw TarballRefused('more than one "$name" in the tarball');
    }
    return found.first;
  }
}

/// Linux, an AppImage: the file at `$APPIMAGE` is replaced.
///
/// AppImage releases use their own targets (`linux-x64-appimage`, …;
/// [currentTargets] gives them on an AppImage), so a tarball is never
/// swapped in for an AppImage. While the app still runs the new file is
/// copied beside the old one (`.<name>.new`) and made executable; once the
/// app has quit, a helper swaps the files and reopens the new one, outside
/// the old one's AppImage environment. The old file stays as `.<name>.old`
/// until the new version's first [confirmStarted].
class AppImageInstaller implements UpdateInstaller {
  /// An installer that ends the app with [quit] (its own shutdown).
  AppImageInstaller({
    required this.quit,
    Map<String, String>? environment,
    String? executable,
    bool Function(String directory)? isWritable,
    StartHelper? start,
    MarkExecutable? markExecutable,
    int? processId,
  }) : _env = environment,
       _exe = executable,
       _writable = isWritable ?? _canWrite,
       _start = start,
       _markExecutable = markExecutable,
       _pid = processId;

  /// Ends the app through its own shutdown.
  final Future<void> Function() quit;

  final Map<String, String>? _env;
  final String? _exe;
  final bool Function(String) _writable;
  final StartHelper? _start;
  final MarkExecutable? _markExecutable;
  final int? _pid;

  /// The variables an AppImage's runtime sets for the image that runs: the
  /// new one sets its own.
  static const runtimeVariables = ['APPDIR', 'APPIMAGE', 'ARGV0', 'OWD'];

  Map<String, String> get _environment => _env ?? Platform.environment;

  /// The AppImage file (`$APPIMAGE`) this app runs from, or null: a
  /// program started from inside another AppImage inherits its variables,
  /// so only an app running from the image's own mount (`$APPDIR`) counts.
  String? get appImage =>
      runsAsAppImage(_environment, _exe ?? Platform.resolvedExecutable)
      ? _environment['APPIMAGE']
      : null;

  @override
  Future<InstallReadiness> readiness() async {
    final path = appImage;
    if (path == null || !p.isAbsolute(path)) {
      return const InstallUnsupported('not run as an AppImage');
    }
    if (await FileSystemEntity.type(path) != FileSystemEntityType.file) {
      return const InstallUnsupported('the AppImage file is not there');
    }
    if (!_writable(p.dirname(path))) {
      return const InstallUnsupported("the AppImage's folder can't be written");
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
    final target = appImage!;
    // Asked twice (now, then again from the app's own quit): one swap.
    if (swapStarted(target)) return _quitFor(mode);
    if (!await _startsWith(file, const [0x7f, 0x45, 0x4c, 0x46])) {
      throw const UpdateFailure(UpdateStage.install, 'not an AppImage');
    }
    final staged = stagedPathFor(target);
    try {
      await removeLeftover(target, staged);
      await removeStaleLock(target);
      await file.copy(staged);
      await (_markExecutable ?? _chmodX)([staged]);
    } catch (e) {
      try {
        await removeLeftover(target, staged);
      } catch (_) {
        // Left for the next try, which clears it first.
      }
      throw UpdateFailure(UpdateStage.install, "couldn't stage: $e");
    }
    try {
      await startSwap(
        folder: file.parent,
        pid: _pid ?? pid,
        target: target,
        staged: staged,
        reopen: mode == InstallMode.now ? [target] : const [],
        environment: {
          for (final MapEntry(:key, :value) in _environment.entries)
            if (!runtimeVariables.contains(key)) key: value,
        },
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

  /// The new version runs: the old file goes.
  @override
  Future<void> confirmStarted() async {
    final target = appImage;
    if (target == null) return;
    // This version is the one that asked for the swap (see above).
    forgetSwap(target);
    await removeLeftover(target, oldPathFor(target));
    await removeLeftover(target, stagedPathFor(target));
  }
}

// `flutter build linux` puts the app in build/linux/<arch>/<mode>/bundle.
bool _isBuildFolder(String folder) => folder.contains('/build/linux/');

// The person's home, a folder of theirs in it (the XDG user folders, in
// English: the names most desktops use), or the root.
const _userFolders = {
  'Desktop',
  'Documents',
  'Downloads',
  'Music',
  'Pictures',
  'Public',
  'Templates',
  'Videos',
};

bool _isUserFolder(String folder, String? home) {
  final path = p.normalize(folder);
  if (path == p.rootPrefix(path)) return true;
  if (home == null || home.isEmpty) return false;
  final homePath = p.normalize(home);
  return path == homePath ||
      (p.dirname(path) == homePath && _userFolders.contains(p.basename(path)));
}

Future<bool> _startsWith(File file, List<int> magic) async {
  final head = await file
      .openRead(0, magic.length)
      .fold<List<int>>([], (all, chunk) => all..addAll(chunk));
  if (head.length < magic.length) return false;
  for (var i = 0; i < magic.length; i++) {
    if (head[i] != magic[i]) return false;
  }
  return true;
}

Future<bool> _isExecutable(File file) async =>
    (await file.stat()).mode & 0x49 != 0;

Future<void> _deleteIfThere(String path) async {
  final dir = Directory(path);
  if (await dir.exists()) await dir.delete(recursive: true);
}

Future<void> _chmodX(List<String> paths) async {
  if (Platform.isWindows) return;
  final result = await Process.run('chmod', ['+x', '--', ...paths]);
  if (result.exitCode != 0) {
    throw FileSystemException('chmod failed: ${result.stderr}', paths.first);
  }
}

bool _canWrite(String directory) {
  try {
    final probe = File(
      p.join(
        directory,
        '.app_self_update_${DateTime.now().microsecondsSinceEpoch}',
      ),
    );
    probe.writeAsStringSync('');
    probe.deleteSync();
    return true;
  } catch (_) {
    return false;
  }
}
