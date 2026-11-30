import 'dart:io';

import 'install_kind.dart';
import 'manual_installer.dart';
import 'update_installer.dart';
import 'windows_inno_installer.dart';

/// The installer for the platform and install the app runs as:
/// [WindowsInnoInstaller] for a per-user Windows install, otherwise
/// [ManualInstaller] (until Linux, macOS and Android get their own).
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
  if (system == 'windows' && kind == InstallKind.perUser) {
    return WindowsInnoInstaller(
      quit: quit,
      extraSwitches: windowsSwitches,
      unattendedSwitches: windowsUnattendedSwitches,
      installKind: kind,
    );
  }
  return ManualInstaller(os: system, installKind: kind);
}
