/// Which release files fit the computer the app runs on.
library;

import 'dart:ffi' show Abi;
import 'dart:io' show Platform;

import 'install/install_kind.dart' show runsAsAppImage;

/// The full targets this app can run, best first: `windows-x64`,
/// `macos-arm64` then `macos-universal`, `linux-x64`, … An empty list on a
/// system this package doesn't update.
///
/// Read from the running process ([Abi.current]): an x64 build running
/// emulated on Windows ARM reports x64, and still finds `windows-x64`. Run
/// as an AppImage ([runsAsAppImage]), only AppImage targets (`linux-x64-appimage`,
/// …): a tarball can't replace an AppImage.
List<String> currentTargets() {
  final targets = targetsFor(Abi.current());
  return Platform.isLinux &&
          runsAsAppImage(Platform.environment, Platform.resolvedExecutable)
      ? appImageTargets(targets)
      : targets;
}

/// The AppImage targets for the Linux [targets] (`linux-x64` gives
/// `linux-x64-appimage`).
List<String> appImageTargets(List<String> targets) => [
  for (final target in targets)
    if (target.startsWith('linux-')) '$target-appimage',
];

/// The targets for [abi], best first (see [currentTargets]).
List<String> targetsFor(Abi abi) => switch (abi) {
  Abi.windowsX64 => const ['windows-x64'],
  // Windows on ARM runs x64 programs emulated.
  Abi.windowsArm64 => const ['windows-arm64', 'windows-x64'],
  Abi.windowsIA32 => const ['windows-x86'],
  Abi.macosArm64 => const ['macos-arm64', 'macos-universal'],
  Abi.macosX64 => const ['macos-x64', 'macos-universal'],
  Abi.linuxX64 => const ['linux-x64'],
  Abi.linuxArm64 => const ['linux-arm64'],
  Abi.linuxArm => const ['linux-arm'],
  // Android: this processor's own APK, then the universal one (never
  // another processor's: it would be slower or wouldn't install).
  Abi.androidArm64 => const ['android-arm64-v8a', 'android'],
  Abi.androidArm => const ['android-armeabi-v7a', 'android'],
  Abi.androidX64 => const ['android-x86_64', 'android'],
  _ => const [],
};
