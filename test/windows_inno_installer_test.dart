import 'dart:io';

import 'package:app_self_update/core.dart';
import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory dir;
  late File installer;
  late UpdateFile entry;
  late List<(String, List<String>)> started;
  late int quits;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('asu-inno-');
    installer = File('${dir.path}/App-Setup.exe')..writeAsBytesSync([1, 2, 3]);
    entry = UpdateFile(
      target: 'windows-x64',
      name: 'App-Setup.exe',
      url: Uri.parse('https://example.com/App-Setup.exe'),
      sha256: crypto.sha256.convert([1, 2, 3]).toString(),
      size: 3,
    );
    started = [];
    quits = 0;
  });
  tearDown(() => dir.delete(recursive: true));

  WindowsInnoInstaller make({
    InstallKind kind = InstallKind.perUser,
    List<String> extra = const [],
    List<String> unattended = const [],
    StartDetached? start,
  }) => WindowsInnoInstaller(
    quit: () async => quits++,
    extraSwitches: extra,
    unattendedSwitches: unattended,
    installKind: kind,
    start: start ?? (exe, args) async => started.add((exe, args)),
  );

  test('now: starts silently, then quits; the installer reopens', () async {
    final start = await make().install(installer, entry);

    expect(start, InstallStart.quitting);
    expect(started.single.$1, installer.path);
    expect(started.single.$2, [
      '/VERYSILENT',
      '/SUPPRESSMSGBOXES',
      '/NORESTART',
    ]);
    expect(quits, 1);
  });

  test('onQuit: only starts it, the app is quitting already', () async {
    final start = await make(
      extra: ['/UPDATE'],
      unattended: ['/NORELAUNCH'],
    ).install(installer, entry, mode: InstallMode.onQuit);

    expect(start, InstallStart.started);
    expect(started.single.$2, [
      '/VERYSILENT',
      '/SUPPRESSMSGBOXES',
      '/NORESTART',
      '/UPDATE',
      '/NORELAUNCH',
    ]);
    expect(quits, 0);
  });

  test("an app's own switches come after the silent ones, in order", () {
    final app = make(extra: ['/UPDATE'], unattended: ['/NORELAUNCH']);

    expect(app.switchesFor(InstallMode.now), [
      '/VERYSILENT',
      '/SUPPRESSMSGBOXES',
      '/NORESTART',
      '/UPDATE',
    ]);
  });

  test('ready only for a per-user install', () async {
    expect((await make().readiness()).isReady, isTrue);
    for (final kind in [
      InstallKind.perMachine,
      InstallKind.packaged,
      InstallKind.portable,
      InstallKind.unknown,
    ]) {
      expect(
        await make(kind: kind).readiness(),
        isA<InstallUnsupported>(),
        reason: kind.name,
      );
    }
  });

  test('an unsupported install never starts', () async {
    await expectLater(
      make(kind: InstallKind.perMachine).install(installer, entry),
      throwsA(
        isA<UpdateFailure>().having(
          (e) => e.stage,
          'stage',
          UpdateStage.unsupported,
        ),
      ),
    );
    expect(started, isEmpty);
    expect(quits, 0);
  });

  test('a file changed since its check never runs', () async {
    installer.writeAsBytesSync([9, 9, 9]);

    await expectLater(
      make().install(installer, entry),
      throwsA(
        isA<UpdateFailure>().having(
          (e) => e.stage,
          'stage',
          UpdateStage.install,
        ),
      ),
    );
    expect(started, isEmpty);
    expect(quits, 0);
  });

  test("the app's quit failing doesn't undo a started install", () async {
    final windows = WindowsInnoInstaller(
      quit: () async => throw StateError('quit broke'),
      installKind: InstallKind.perUser,
      start: (exe, args) async => started.add((exe, args)),
    );

    expect(await windows.install(installer, entry), InstallStart.quitting);
    expect(started, hasLength(1));
  });

  test('an installer that cannot start fails at install, no quit', () async {
    final failing = make(
      start: (_, _) async => throw const ProcessException('x', [], 'denied'),
    );

    await expectLater(
      failing.install(installer, entry),
      throwsA(isA<UpdateFailure>()),
    );
    expect(quits, 0);
  });

  test('nothing to open, nothing pending, no results', () async {
    final windows = make();

    expect(await windows.openSettings(), isFalse);
    expect(await windows.reopenPending(), isFalse);
    expect(await windows.results.isEmpty, isTrue);
    await windows.confirmStarted();
  });
}
