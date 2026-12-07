/// How the running app was installed, which decides whether it may update
/// itself.
library;

import 'dart:io';

import 'package:path/path.dart' as p;

/// How the running app was installed.
enum InstallKind {
  /// By an Inno Setup installer for this user only: under
  /// `%LOCALAPPDATA%\Programs`, with Inno's `unins000.dat` beside it. The app
  /// may update itself.
  perUser,

  /// For all users, in a folder that needs an administrator (Program
  /// Files): not unattended.
  perMachine,

  /// Managed by a store or a sandbox (MSIX, the Mac App Store, Flatpak,
  /// Snap): never updated by the app.
  packaged,

  /// Installed by the system's package manager (`/usr`, `/opt`): never
  /// updated by the app.
  system,

  /// An AppImage (`$APPIMAGE`).
  appImage,

  /// A folder the person unpacked themselves (a portable zip, a tarball, an
  /// `.app` in a writable folder).
  portable,

  /// A macOS app run from a random read-only path because it was opened
  /// before being moved: it can't update itself.
  translocated,

  /// It can't tell.
  unknown,
}

/// How the app at [executable] (default: this process) was installed.
///
/// [environment], [os] and [isWritable] are for tests. When unsure, it says
/// [InstallKind.unknown], never a guess.
InstallKind detectInstallKind({
  String? executable,
  Map<String, String>? environment,
  String? os,
  bool Function(String directory)? isWritable,
  bool Function(String path)? exists,
}) {
  final exe = executable ?? Platform.resolvedExecutable;
  final env = environment ?? Platform.environment;
  final system = os ?? Platform.operatingSystem;
  final writable = isWritable ?? _isWritable;
  final present = exists ?? (path) => File(path).existsSync();
  switch (system) {
    case 'windows':
      return _windows(exe, env, writable, present);
    case 'linux':
      return _linux(exe, env, writable, present);
    case 'macos':
      return _macos(exe, writable, present);
    default:
      return InstallKind.unknown;
  }
}

InstallKind _windows(
  String exe,
  Map<String, String> env,
  bool Function(String) writable,
  bool Function(String) present,
) {
  final path = exe.toLowerCase();
  if (path.contains(r'\windowsapps\')) return InstallKind.packaged;
  bool under(String? root) =>
      root != null &&
      root.isNotEmpty &&
      p.windows.isWithin(root.toLowerCase(), path);
  if (under(env['ProgramFiles']) ||
      under(env['ProgramFiles(x86)']) ||
      under(env['ProgramW6432'])) {
    return InstallKind.perMachine;
  }
  final local = env['LOCALAPPDATA'];
  if (local != null && under(p.windows.join(local, 'Programs'))) {
    // Only an Inno Setup install leaves its uninstaller data beside the
    // app: a portable copy or another installer's install there isn't one
    // the app's installer updates in place.
    final innoData = p.windows.join(p.windows.dirname(exe), 'unins000.dat');
    return present(innoData) ? InstallKind.perUser : InstallKind.unknown;
  }
  return writable(p.windows.dirname(exe))
      ? InstallKind.portable
      : InstallKind.unknown;
}

InstallKind _linux(
  String exe,
  Map<String, String> env,
  bool Function(String) writable,
  bool Function(String) present,
) {
  if (runsAsAppImage(env, exe)) return InstallKind.appImage;
  if ((env['FLATPAK_ID'] ?? '').isNotEmpty || present('/.flatpak-info')) {
    return InstallKind.packaged;
  }
  if ((env['SNAP'] ?? '').isNotEmpty) return InstallKind.packaged;
  final dir = p.posix.dirname(exe);
  if (writable(dir)) return InstallKind.portable;
  if (exe.startsWith('/usr/') || exe.startsWith('/opt/')) {
    return InstallKind.system;
  }
  return InstallKind.unknown;
}

InstallKind _macos(
  String exe,
  bool Function(String) writable,
  bool Function(String) present,
) {
  if (exe.contains('/AppTranslocation/')) return InstallKind.translocated;
  final app = _appBundle(exe);
  if (app == null) return InstallKind.unknown;
  if (present(p.posix.join(app, 'Contents', '_MASReceipt', 'receipt'))) {
    return InstallKind.packaged;
  }
  return writable(p.posix.dirname(app))
      ? InstallKind.portable
      : InstallKind.unknown;
}

/// The `.app` folder holding [exe] (`…/My.app/Contents/MacOS/my`), or null.
String? _appBundle(String exe) {
  var dir = p.posix.dirname(exe);
  while (dir != p.posix.dirname(dir)) {
    if (dir.endsWith('.app')) return dir;
    dir = p.posix.dirname(dir);
  }
  return null;
}

bool _isWritable(String directory) {
  final probe = File(
    p.join(directory, '.update-probe-${DateTime.now().microsecondsSinceEpoch}'),
  );
  try {
    probe.writeAsStringSync('');
    probe.deleteSync();
    return true;
  } catch (_) {
    return false;
  }
}

/// Whether the program at [executable] runs from an AppImage: `$APPIMAGE`
/// names the file and the program lies inside the image's mount
/// (`$APPDIR`). A program started from inside another AppImage (a terminal,
/// an editor) inherits both variables but runs from elsewhere: not one.
bool runsAsAppImage(Map<String, String> environment, String executable) {
  final image = environment['APPIMAGE'] ?? '';
  final mount = environment['APPDIR'] ?? '';
  return image.isNotEmpty &&
      mount.isNotEmpty &&
      p.posix.isWithin(mount, executable);
}
