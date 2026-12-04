import 'dart:io';

import 'install_kind.dart';
import 'linux_installers.dart';
import 'mac_app_installer.dart';
import 'manual_installer.dart';
import 'update_installer.dart';
import 'windows_inno_installer.dart';

/// The installer for the platform and install the app runs as:
/// [WindowsInnoInstaller] for a per-user Windows install,
/// [LinuxFolderInstaller] for a Linux folder (tarball) install,
/// [AppImageInstaller] for an AppImage, [MacAppInstaller] for a macOS
/// `.app` the person can replace, otherwise [ManualInstaller].
/// Android's installer is `AndroidApkInstaller` (it needs Flutter, so the
/// facade picks it).
///
/// [quit] ends the app through its own shutdown. [windowsSwitches] and
/// [windowsUnattendedSwitches] are the app's own Inno Setup switches
/// (`/UPDATE`, `/NORELAUNCH`). [os] and [installKind] are for tests.
UpdateInstaller installerForPlatform({
  required Future<void> Function() quit,
  List<String> windowsSwitches = const [],
  List<String> windowsUnattendedSwitches = const [],
  String? os,
  InstallKind? installKind,
}) {
  final system = os ?? Platform.operatingSystem;
  final kind = installKind ?? detectInstallKind(os: system);
  return switch ((system, kind)) {
    ('windows', InstallKind.perUser) => WindowsInnoInstaller(
      quit: quit,
      extraSwitches: windowsSwitches,
      unattendedSwitches: windowsUnattendedSwitches,
      installKind: kind,
    ),
    ('linux', InstallKind.portable) => LinuxFolderInstaller(
      quit: quit,
      installKind: kind,
    ),
    ('linux', InstallKind.appImage) => AppImageInstaller(quit: quit),
    ('macos', InstallKind.portable) => MacAppInstaller(
      quit: quit,
      installKind: kind,
    ),
    _ => ManualInstaller(os: system, installKind: kind),
  };
}
