// The installers against the real system: real `sh`, `tar`, `mv`, `kill`,
// `hdiutil`, `ditto`, `codesign`, `xattr` and `open`, with small stand-in
// apps. Linux and macOS only (the workflow runs them on GitHub's machines);
// `flutter test --tags real-os`.
@TestOn('linux || mac-os')
@Tags(['real-os'])
library;

import 'dart:io';

import 'package:app_self_update/core.dart';
import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

UpdateFile _entryFor(File file, String target) => UpdateFile(
  target: target,
  name: p.basename(file.path),
  url: Uri.parse('https://example.com/${p.basename(file.path)}'),
  sha256: crypto.sha256.convert(file.readAsBytesSync()).toString(),
  size: file.lengthSync(),
);

Future<void> _sh(String script, {String? cwd}) async {
  final result = await Process.run('/bin/sh', [
    '-c',
    script,
  ], workingDirectory: cwd);
  if (result.exitCode != 0) {
    fail('`$script` failed: ${result.stderr}');
  }
}

/// Waits for [file] to exist (the reopened app writes it).
Future<void> _waitFor(
  File file, {
  Duration within = const Duration(seconds: 30),
}) async {
  final end = DateTime.now().add(within);
  while (!file.existsSync()) {
    if (DateTime.now().isAfter(end)) fail('${file.path} never appeared');
    await Future<void>.delayed(const Duration(milliseconds: 200));
  }
}

/// Waits for the swap helper to log [line].
Future<void> _waitForLog(Directory updates, String line) async {
  final log = File(p.join(updates.path, swapLogName));
  final end = DateTime.now().add(const Duration(seconds: 30));
  while (!log.existsSync() || !log.readAsStringSync().contains(line)) {
    if (DateTime.now().isAfter(end)) fail('the helper never logged "$line"');
    await Future<void>.delayed(const Duration(milliseconds: 200));
  }
}

/// A stand-in for the running app: a process that ends after [seconds].
Future<Process> _app(int seconds) => Process.start('sleep', ['$seconds']);

void main() {
  late Directory dir;
  late Directory updates;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('asu-real-');
    // macOS's temp folder is a link (/var to /private/var): use the real path.
    dir = Directory(dir.resolveSymbolicLinksSync());
    updates = Directory(p.join(dir.path, 'updates'))..createSync();
  });
  tearDown(() => dir.deleteSync(recursive: true));

  group('the swap helper', () {
    late String target;
    late String staged;

    setUp(() {
      target = p.join(dir.path, 'app');
      staged = stagedPathFor(target);
      Directory(target).createSync();
      File(p.join(target, 'version')).writeAsStringSync('old');
      Directory(staged).createSync();
      File(p.join(staged, 'version')).writeAsStringSync('new');
    });

    test('waits for the app, swaps, keeps the old copy, reopens', () async {
      final app = await _app(2);
      final reopened = File(p.join(dir.path, 'reopened'));

      await startSwap(
        folder: updates,
        pid: app.pid,
        target: target,
        staged: staged,
        reopen: ['/bin/sh', '-c', 'echo yes > "${reopened.path}"'],
      );
      // Still running: nothing has moved yet.
      await Future<void>.delayed(const Duration(milliseconds: 500));
      expect(File(p.join(target, 'version')).readAsStringSync(), 'old');

      await app.exitCode;
      await _waitFor(reopened);
      expect(File(p.join(target, 'version')).readAsStringSync(), 'new');
      expect(
        File(p.join(oldPathFor(target), 'version')).readAsStringSync(),
        'old',
      );
      expect(Directory(staged).existsSync(), isFalse);
      final log = File(p.join(updates.path, swapLogName)).readAsStringSync();
      expect(log, contains('swapped'));
    });

    test('a swap that fails puts the old copy back and reopens it', () async {
      final app = await _app(1);
      final reopened = File(p.join(dir.path, 'reopened'));
      Directory(staged).deleteSync(recursive: true);

      await startSwap(
        folder: updates,
        pid: app.pid,
        target: target,
        staged: staged,
        reopen: ['/bin/sh', '-c', 'echo yes > "${reopened.path}"'],
      );
      await app.exitCode;
      await _waitFor(reopened);

      expect(File(p.join(target, 'version')).readAsStringSync(), 'old');
      expect(Directory(oldPathFor(target)).existsSync(), isFalse);
      final log = File(p.join(updates.path, swapLogName)).readAsStringSync();
      expect(log, contains('putting the old copy back'));
    });

    test('paths with spaces and quotes stay arguments', () async {
      final odd = p.join(dir.path, "it's an \"app\" folder");
      Directory(target).renameSync(odd);
      final oddStaged = stagedPathFor(odd);
      Directory(staged).renameSync(oddStaged);
      final app = await _app(1);
      final reopened = File(p.join(dir.path, 'reopened'));

      await startSwap(
        folder: updates,
        pid: app.pid,
        target: odd,
        staged: oddStaged,
        reopen: ['/bin/sh', '-c', 'echo yes > "${reopened.path}"'],
      );
      await app.exitCode;
      await _waitFor(reopened);

      expect(File(p.join(odd, 'version')).readAsStringSync(), 'new');
    });
  });

  group('Linux', skip: !Platform.isLinux, () {
    test(
      'a tarball install updates, reopens, and drops the old folder',
      () async {
        // The installed app: a script named like the running executable.
        final appFolder = p.join(dir.path, 'share', 'toy', 'app');
        final exe = p.join(appFolder, 'toy');
        final marker = File(p.join(dir.path, 'started'));
        String toy(String version) =>
            '#!/bin/sh\necho $version > "${marker.path}"\n';
        Directory(p.join(appFolder, 'lib')).createSync(recursive: true);
        Directory(
          p.join(appFolder, 'data', 'flutter_assets'),
        ).createSync(recursive: true);
        File(exe).writeAsStringSync(toy('1.0.0'));
        await _sh('chmod +x "$exe"');

        // The release: toy-1.1.0/{toy,lib/libtoy.so}, made by the real tar.
        final build = p.join(dir.path, 'build', 'toy-1.1.0');
        Directory(p.join(build, 'lib')).createSync(recursive: true);
        File(p.join(build, 'toy')).writeAsStringSync(toy('1.1.0'));
        File(p.join(build, 'lib', 'libtoy.so')).writeAsStringSync('lib');
        Directory(
          p.join(build, 'data', 'flutter_assets'),
        ).createSync(recursive: true);
        File(
          p.join(build, 'data', 'flutter_assets', 'AssetManifest.json'),
        ).writeAsStringSync('{}');
        await _sh('chmod +x "${p.join(build, 'toy')}"');
        final tarball = File(
          p.join(updates.path, 'toy-1.1.0-linux-x64.tar.gz'),
        );
        await _sh(
          'tar -czf "${tarball.path}" toy-1.1.0',
          cwd: p.join(dir.path, 'build'),
        );

        final app = await _app(2);
        final installer = LinuxFolderInstaller(
          quit: () async {},
          executable: exe,
          processId: app.pid,
        );
        expect(await installer.readiness(), isA<InstallReady>());

        final start = await installer.install(
          tarball,
          _entryFor(tarball, 'linux-x64'),
        );
        expect(start, InstallStart.quitting);
        await app.exitCode;
        await _waitFor(marker);

        expect(marker.readAsStringSync().trim(), '1.1.0');
        expect(
          File(p.join(appFolder, 'lib', 'libtoy.so')).existsSync(),
          isTrue,
        );
        expect(Directory(oldPathFor(appFolder)).existsSync(), isTrue);

        await installer.confirmStarted();
        expect(Directory(oldPathFor(appFolder)).existsSync(), isFalse);
        expect(File(exe).existsSync(), isTrue);
      },
    );

    test('an AppImage is replaced and stays executable', () async {
      final apps = Directory(p.join(dir.path, 'Applications'))..createSync();
      final image = File(p.join(apps.path, 'Toy.AppImage'));
      File('/bin/true').copySync(image.path);
      final release = File(p.join(updates.path, 'Toy-1.1.0.AppImage'));
      File('/bin/false').copySync(release.path);

      final app = await _app(1);
      final installer = AppImageInstaller(
        quit: () async {},
        environment: {
          ...Platform.environment,
          'APPIMAGE': image.path,
          'APPDIR': '/tmp/.mount_toy',
        },
        executable: '/tmp/.mount_toy/AppRun',
        processId: app.pid,
      );
      expect(await installer.readiness(), isA<InstallReady>());

      await installer.install(
        release,
        _entryFor(release, 'linux-x64-appimage'),
        mode: InstallMode.onQuit,
      );
      await app.exitCode;
      await _waitForLog(updates, 'swapped');
      expect(File(oldPathFor(image.path)).existsSync(), isTrue);

      expect(image.readAsBytesSync(), File('/bin/false').readAsBytesSync());
      final run = await Process.run(image.path, const []);
      expect(
        run.exitCode,
        1,
        reason: 'the swapped file runs: it is /bin/false',
      );
    });
  });

  group('macOS', skip: !Platform.isMacOS, () {
    // A tiny .app whose executable writes its version to [marker].
    Future<String> toyApp(String parent, String version, File marker) async {
      final app = p.join(parent, 'Toy.app');
      final macos = Directory(p.join(app, 'Contents', 'MacOS'))
        ..createSync(recursive: true);
      final exe = p.join(macos.path, 'Toy');
      File(
        exe,
      ).writeAsStringSync('#!/bin/sh\necho $version > "${marker.path}"\n');
      File(p.join(app, 'Contents', 'Info.plist')).writeAsStringSync('''
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>com.example.toy</string>
<key>CFBundleExecutable</key><string>Toy</string>
<key>CFBundleName</key><string>Toy</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$version</string>
</dict></plist>
''');
      await _sh('chmod +x "$exe" && codesign --force --deep -s - "$app"');
      return app;
    }

    test('a .dmg update swaps the .app, signed, without quarantine, and '
        'reopens it', () async {
      final marker = File(p.join(dir.path, 'started'));
      final applications = Directory(p.join(dir.path, 'Applications'))
        ..createSync();
      final app = await toyApp(applications.path, '1.0.0', marker);

      final image = Directory(p.join(dir.path, 'image'))..createSync();
      await toyApp(image.path, '1.1.0', marker);
      await _sh('ln -s /Applications "${p.join(image.path, 'Applications')}"');
      final dmg = File(p.join(updates.path, 'Toy-1.1.0.dmg'));
      // "Resource busy" is common on hosted Macs: a few tries.
      for (var attempt = 1; ; attempt++) {
        final made = await Process.run('/usr/bin/hdiutil', [
          'create',
          '-quiet',
          '-volname',
          'Toy',
          '-srcfolder',
          image.path,
          '-format',
          'UDZO',
          dmg.path,
        ]);
        if (made.exitCode == 0) break;
        if (attempt == 4) fail('hdiutil create: ${made.stderr}');
        await Future<void>.delayed(Duration(seconds: 2 * attempt));
      }

      final runner = await _app(2);
      final installer = MacAppInstaller(
        quit: () async {},
        executable: p.join(app, 'Contents', 'MacOS', 'Toy'),
        processId: runner.pid,
      );
      expect(await installer.readiness(), isA<InstallReady>());

      final start = await installer.install(
        dmg,
        _entryFor(dmg, 'macos-universal'),
      );
      expect(start, InstallStart.quitting);
      // Nothing left mounted.
      final mounts = await Process.run('/sbin/mount', const []);
      expect('${mounts.stdout}', isNot(contains(updates.path)));

      await runner.exitCode;
      await _waitFor(marker);
      expect(marker.readAsStringSync().trim(), '1.1.0');

      final verify = await Process.run('/usr/bin/codesign', [
        '--verify',
        '--deep',
        '--strict',
        app,
      ]);
      expect(verify.exitCode, 0, reason: '${verify.stderr}');
      final xattr = await Process.run('/usr/bin/xattr', ['-r', '-l', app]);
      expect('${xattr.stdout}', isNot(contains('com.apple.quarantine')));

      await installer.confirmStarted();
      expect(Directory(oldPathFor(app)).existsSync(), isFalse);
    });
  });
}
