import 'dart:ffi' show Abi;

import 'package:app_self_update/core.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('each desktop gets its own target first, then what still runs', () {
    expect(targetsFor(Abi.windowsX64), ['windows-x64']);
    expect(targetsFor(Abi.windowsArm64), ['windows-arm64', 'windows-x64']);
    expect(targetsFor(Abi.macosArm64), ['macos-arm64', 'macos-universal']);
    expect(targetsFor(Abi.macosX64), ['macos-x64', 'macos-universal']);
    expect(targetsFor(Abi.linuxX64), ['linux-x64']);
    expect(targetsFor(Abi.linuxArm64), ['linux-arm64']);
  });

  test("Android: this processor's APK, then the universal one", () {
    expect(targetsFor(Abi.androidArm64), ['android-arm64-v8a', 'android']);
    expect(targetsFor(Abi.androidArm), ['android-armeabi-v7a', 'android']);
    expect(targetsFor(Abi.androidX64), ['android-x86_64', 'android']);
  });

  test('a system this package does not update gets none', () {
    expect(targetsFor(Abi.iosArm64), isEmpty);
    expect(targetsFor(Abi.fuchsiaX64), isEmpty);
  });

  test('the running computer has targets (tests run on a desktop)', () {
    expect(currentTargets(), isNotEmpty);
  });
}
