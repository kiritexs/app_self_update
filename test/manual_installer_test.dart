import 'dart:io';

import 'package:app_self_update/core.dart';
import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory dir;
  late File file;
  late UpdateFile entry;
  late List<(String, List<String>)> opened;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('asu-manual-');
    file = File('${dir.path}/App-1.3.0.dmg')..writeAsBytesSync([4, 5, 6]);
    entry = UpdateFile(
      target: 'macos-universal',
      name: 'App-1.3.0.dmg',
      url: Uri.parse('https://example.com/App-1.3.0.dmg'),
      sha256: crypto.sha256.convert([4, 5, 6]).toString(),
      size: 3,
    );
    opened = [];
  });
  tearDown(() => dir.delete(recursive: true));

  ManualInstaller make(String os, {InstallKind kind = InstallKind.portable}) =>
      ManualInstaller(
        os: os,
        installKind: kind,
        start: (exe, args) async => opened.add((exe, args)),
      );

  test("each system opens the file with its own handler", () async {
    expect(
      await make('macos').install(file, entry),
      InstallStart.handedToPerson,
    );
    expect(opened.last.$1, 'open');
    expect(opened.last.$2, [file.path]);

    await make('windows').install(file, entry);
    expect(opened.last.$1, 'explorer');
    expect(opened.last.$2, [file.path]);

    // A tarball can't be opened into place: its folder is shown.
    await make('linux').install(file, entry);
    expect(opened.last.$1, 'xdg-open');
    expect(opened.last.$2, [dir.path]);
  });

  test('a store, package manager or translocated app only notifies', () async {
    for (final kind in [
      InstallKind.packaged,
      InstallKind.system,
      InstallKind.translocated,
    ]) {
      final manual = make('linux', kind: kind);
      expect(await manual.readiness(), isA<InstallUnsupported>());
      await expectLater(
        manual.install(file, entry),
        throwsA(
          isA<UpdateFailure>().having(
            (e) => e.stage,
            'stage',
            UpdateStage.unsupported,
          ),
        ),
      );
    }
    expect(opened, isEmpty);
  });

  test('a file changed since its check is never opened', () async {
    file.writeAsBytesSync([0, 0, 0]);

    await expectLater(make('macos').install(file, entry), throwsA(anything));
    expect(opened, isEmpty);
  });

  test("can't tell how it was installed: notify, never hand over", () async {
    expect(
      await make('windows', kind: InstallKind.unknown).readiness(),
      isA<InstallUnsupported>(),
    );
  });

  test('a system without an installer yet: notify', () async {
    for (final os in ['android', 'ios', 'fuchsia']) {
      expect(await make(os).readiness(), isA<InstallUnsupported>(), reason: os);
    }
  });

  test(
    'a per-user, per-machine, portable or AppImage install is ready',
    () async {
      for (final kind in [
        InstallKind.perUser,
        InstallKind.perMachine,
        InstallKind.portable,
        InstallKind.appImage,
      ]) {
        expect(
          (await make('linux', kind: kind).readiness()).isReady,
          isTrue,
          reason: kind.name,
        );
      }
    },
  );

  test('a release page opens the same way', () async {
    await make('windows').open('https://github.com/me/app/releases/tag/v1');

    expect(opened.single.$2.single, startsWith('https://github.com/'));
  });
}
