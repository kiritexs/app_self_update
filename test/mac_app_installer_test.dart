import 'dart:io';

import 'package:app_self_update/core.dart';
import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

// macOS paths with forward slashes, which Windows' file APIs take too.
String _slash(String path) => path.replaceAll(r'\', '/');

void _copyDir(String from, String to) {
  Directory(to).createSync(recursive: true);
  for (final entity in Directory(from).listSync(recursive: true)) {
    final relative = p.relative(entity.path, from: from);
    final target = p.join(to, relative);
    if (entity is Directory) {
      Directory(target).createSync(recursive: true);
    } else if (entity is File) {
      Directory(p.dirname(target)).createSync(recursive: true);
      entity.copySync(target);
    }
  }
}

void main() {
  late Directory dir;
  late String app;
  late String exe;
  late File dmg;
  late UpdateFile entry;
  late List<List<String>> ran;
  late List<List<String>> started;
  late int quits;
  // What the fake tools answer.
  late String imageAppName;
  late String imageAppId;
  late int codesignExit;
  late int attachExit;
  late String owner;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('asu-mac-');
    app = _slash(p.join(dir.path, 'Applications', 'Example.app'));
    exe = '$app/Contents/MacOS/Example';
    File(exe)
      ..createSync(recursive: true)
      ..writeAsStringSync('old');
    final updates = Directory(p.join(dir.path, 'updates'))..createSync();
    dmg = File(p.join(updates.path, 'Example-1.3.0.dmg'))
      ..writeAsStringSync('a disk image');
    entry = UpdateFile(
      target: 'macos-universal',
      name: 'Example-1.3.0.dmg',
      url: Uri.parse('https://example.com/Example-1.3.0.dmg'),
      sha256: crypto.sha256.convert(dmg.readAsBytesSync()).toString(),
      size: dmg.lengthSync(),
    );
    ran = [];
    started = [];
    quits = 0;
    imageAppName = 'Example.app';
    imageAppId = 'com.example.app';
    codesignExit = 0;
    attachExit = 0;
    owner = '501';
  });
  tearDown(() => dir.deleteSync(recursive: true));

  Future<ProcessResult> run(String tool, List<String> args) async {
    ran.add([p.posix.basename(tool), ...args]);
    ProcessResult ok([Object out = '']) => ProcessResult(0, 0, out, '');
    switch (p.posix.basename(tool)) {
      case 'hdiutil' when args.first == 'attach':
        if (attachExit != 0) return ProcessResult(0, attachExit, '', 'bad');
        final mount = args[args.indexOf('-mountpoint') + 1];
        final image = '$mount/$imageAppName';
        File('$image/Contents/MacOS/Example')
          ..createSync(recursive: true)
          ..writeAsStringSync('new');
        File('$image/Contents/Info.plist').writeAsStringSync(imageAppId);
        return ok();
      case 'hdiutil':
        // Detach: the image goes away.
        final mount = args.last;
        for (final entity in Directory(mount).listSync()) {
          entity.deleteSync(recursive: true);
        }
        return ok();
      case 'PlistBuddy':
        final plist = args.last;
        return plist.startsWith(app)
            ? ok('com.example.app\n')
            : ok('${File(plist).readAsStringSync()}\n');
      case 'ditto':
        _copyDir(args[1], args[2]);
        return ok();
      case 'codesign':
        return ProcessResult(0, codesignExit, '', 'invalid signature');
      case 'stat':
        return ok('$owner\n');
      case 'id':
        return ok('501\n');
    }
    return ProcessResult(0, 127, '', 'no such tool');
  }

  MacAppInstaller installer({
    InstallKind kind = InstallKind.portable,
    String? executable,
    Map<String, String> env = const {},
  }) => MacAppInstaller(
    quit: () async => quits++,
    executable: executable ?? exe,
    environment: env,
    installKind: kind,
    run: run,
    start: (executable, arguments, {environment}) async =>
        started.add([executable, ...arguments]),
    processId: 4242,
  );

  Matcher failsWith(String reason) => throwsA(
    isA<UpdateFailure>().having((e) => e.reason, 'reason', contains(reason)),
  );

  group('readiness', () {
    test('ready for an .app this user can replace', () async {
      expect(await installer().readiness(), isA<InstallReady>());
    });

    test(
      'never from a disk image, sandboxed, translocated or the store',
      () async {
        expect(
          await installer(
            executable: '/Volumes/Example/Example.app/Contents/MacOS/Example',
          ).readiness(),
          isA<InstallUnsupported>(),
        );
        expect(
          await installer(
            env: const {'APP_SANDBOX_CONTAINER_ID': 'com.example.app'},
          ).readiness(),
          isA<InstallUnsupported>(),
        );
        expect(
          await installer(kind: InstallKind.translocated).readiness(),
          isA<InstallUnsupported>(),
        );
        expect(
          await installer(kind: InstallKind.packaged).readiness(),
          isA<InstallUnsupported>(),
        );
        expect(
          await installer(executable: '/usr/local/bin/example').readiness(),
          isA<InstallUnsupported>(),
        );
      },
    );

    test('an .app another user owns is left alone', () async {
      owner = '0';
      expect(
        await installer().readiness(),
        isA<InstallUnsupported>().having(
          (r) => r.reason,
          'reason',
          contains('another user'),
        ),
      );
    });
  });

  group('install', () {
    test('copied beside the app from the image, then swapped', () async {
      final start = await installer().install(dmg, entry);

      expect(start, InstallStart.quitting);
      expect(quits, 1);
      final staged = stagedPathFor(app);
      expect(File('$staged/Contents/MacOS/Example').readAsStringSync(), 'new');
      expect(File(exe).readAsStringSync(), 'old');
      // Mounted out of sight, copied without quarantine, checked, detached.
      final attach = ran.firstWhere((c) => c[0] == 'hdiutil');
      expect(attach.sublist(1, 5), [
        'attach',
        '-nobrowse',
        '-readonly',
        '-noautoopen',
      ]);
      expect(ran.firstWhere((c) => c[0] == 'ditto')[1], '--noqtn');
      expect(ran.firstWhere((c) => c[0] == 'codesign').sublist(1, 4), [
        '--verify',
        '--deep',
        '--strict',
      ]);
      expect(ran.last.sublist(0, 2), ['hdiutil', 'detach']);
      final mount = attach[6];
      expect(Directory(mount).existsSync(), isFalse);
      // Reopened with `open`, never `open -n`.
      final helper = started.single;
      expect(helper.sublist(3, 6), [app, staged, oldPathFor(app)]);
      expect(helper.sublist(helper.length - 2), ['/usr/bin/open', app]);
    });

    test('another app in the image is refused, and detached', () async {
      imageAppId = 'com.example.other';

      await expectLater(
        installer().install(dmg, entry),
        failsWith('another app'),
      );
      expect(Directory(stagedPathFor(app)).existsSync(), isFalse);
      expect(ran.last.sublist(0, 2), ['hdiutil', 'detach']);
      expect(started, isEmpty);
    });

    test('an image without this app is refused', () async {
      imageAppName = 'Other.app';

      await expectLater(
        installer().install(dmg, entry),
        failsWith('no Example.app'),
      );
    });

    test('a broken signature is refused and the copy removed', () async {
      codesignExit = 1;

      await expectLater(
        installer().install(dmg, entry),
        failsWith('signature is broken'),
      );
      expect(Directory(stagedPathFor(app)).existsSync(), isFalse);
    });

    test('a file that is not a disk image is refused', () async {
      attachExit = 1;

      await expectLater(
        installer().install(dmg, entry),
        failsWith('not a disk image'),
      );
      expect(ran.where((c) => c[0] == 'hdiutil'), hasLength(1));
    });

    test('unattended: no reopening, and the app quits by itself', () async {
      final start = await installer().install(
        dmg,
        entry,
        mode: InstallMode.onQuit,
      );

      expect(start, InstallStart.started);
      expect(quits, 0);
      expect(started.single, hasLength(7));
    });
  });

  test('after an install here, the new version still clears up', () async {
    // The swap guard must not outlive the version that asked for it.
    await installer().install(dmg, entry);
    Directory(oldPathFor(app)).createSync(recursive: true);

    await installer().confirmStarted();

    expect(Directory(oldPathFor(app)).existsSync(), isFalse);
    expect(Directory(stagedPathFor(app)).existsSync(), isFalse);
  });

  test('once the new version runs, the old bundle goes', () async {
    File('${oldPathFor(app)}/Contents/MacOS/Example')
      ..createSync(recursive: true)
      ..writeAsStringSync('old');

    await installer().confirmStarted();

    expect(Directory(oldPathFor(app)).existsSync(), isFalse);
    expect(File(exe).existsSync(), isTrue);
  });
}
