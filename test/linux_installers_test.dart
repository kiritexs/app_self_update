import 'dart:convert';
import 'dart:io';

import 'package:app_self_update/core.dart';
import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

class _Started {
  _Started(this.executable, this.arguments, this.environment);

  final String executable;
  final List<String> arguments;
  final Map<String, String>? environment;
}

UpdateFile _entryFor(File file, String target) => UpdateFile(
  target: target,
  name: p.basename(file.path),
  url: Uri.parse('https://example.com/${p.basename(file.path)}'),
  sha256: crypto.sha256.convert(file.readAsBytesSync()).toString(),
  size: file.lengthSync(),
);

void main() {
  late Directory dir;
  late Directory updates;
  late List<_Started> started;
  late List<String> executables;
  late int quits;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('asu-linux-');
    updates = Directory(p.join(dir.path, 'updates'))..createSync();
    started = [];
    executables = [];
    quits = 0;
  });
  tearDown(() => dir.deleteSync(recursive: true));

  Future<void> start(
    String executable,
    List<String> arguments, {
    Map<String, String>? environment,
  }) async => started.add(_Started(executable, arguments, environment));

  Future<void> quit() async => quits++;

  group('a folder install', () {
    late String exe;

    setUp(() {
      // ~/.local/share/app/app/app, as an install script would leave it.
      final app = Directory(p.join(dir.path, 'share', 'app', 'app'))
        ..createSync(recursive: true);
      exe = p.join(app.path, 'app');
      File(exe).writeAsStringSync('old');
      Directory(p.join(app.path, 'lib')).createSync();
      Directory(
        p.join(app.path, 'data', 'flutter_assets'),
      ).createSync(recursive: true);
    });

    LinuxFolderInstaller installer({
      InstallKind kind = InstallKind.portable,
      bool writable = true,
      String? executable,
    }) => LinuxFolderInstaller(
      quit: quit,
      executable: executable ?? exe,
      environment: {'HOME': p.join(dir.path, 'home')},
      installKind: kind,
      isWritable: (_) => writable,
      start: start,
      markExecutable: (paths) async => executables.addAll(paths),
      processId: 4242,
    );

    File tarball(List<ArchiveFile> files) {
      final archive = Archive();
      files.forEach(archive.add);
      final bytes = const GZipEncoder().encodeBytes(
        TarEncoder().encodeBytes(archive),
      );
      return File(p.join(updates.path, 'app-1.3.0-linux-x64.tar.gz'))
        ..writeAsBytesSync(bytes);
    }

    File release() => tarball([
      ArchiveFile.bytes('app-1.3.0/app', utf8.encode('new'))..mode = 0x1ed,
      ArchiveFile.bytes('app-1.3.0/lib/libapp.so', utf8.encode('lib')),
      ArchiveFile.bytes(
        'app-1.3.0/data/flutter_assets/AssetManifest.json',
        utf8.encode('{}'),
      ),
      ArchiveFile.bytes('app-1.3.0/install.sh', utf8.encode('#!/bin/sh')),
    ]);

    test('ready for a folder the person can replace', () async {
      expect(await installer().readiness(), isA<InstallReady>());
      expect(
        await installer(kind: InstallKind.system).readiness(),
        isA<InstallUnsupported>(),
      );
      expect(
        await installer(writable: false).readiness(),
        isA<InstallUnsupported>(),
      );
      expect(
        await installer(
          executable: '/home/me/app/build/linux/x64/release/bundle/app',
        ).readiness(),
        isA<InstallUnsupported>().having(
          (r) => r.reason,
          'reason',
          contains('build folder'),
        ),
      );
    });

    test('unpacked beside the app, then swapped once it quits', () async {
      final file = release();
      final appFolder = p.dirname(exe);

      final start = await installer().install(
        file,
        _entryFor(file, 'linux-x64'),
      );

      expect(start, InstallStart.quitting);
      expect(quits, 1);
      final staged = stagedPathFor(appFolder);
      expect(File(p.join(staged, 'app')).readAsStringSync(), 'new');
      expect(File(p.join(staged, 'install.sh')).existsSync(), isTrue);
      // The app itself is untouched until the helper runs.
      expect(File(exe).readAsStringSync(), 'old');
      expect(Directory('$staged.unpack').existsSync(), isFalse);
      // Marked from the tarball's mode (and again on a system without
      // modes, as Windows here).
      expect(executables.first, p.join('$staged.unpack', 'app-1.3.0', 'app'));

      final helper = started.single;
      expect(helper.executable, '/bin/sh');
      expect(helper.arguments, [
        p.join(updates.path, swapScriptName),
        '4242',
        appFolder,
        staged,
        oldPathFor(appFolder),
        p.join(updates.path, swapLogName),
        exe,
      ]);
      expect(
        File(p.join(updates.path, swapScriptName)).readAsStringSync(),
        swapScript.replaceAll('\r', ''),
      );
      expect(
        File(p.join(updates.path, swapScriptName)).readAsStringSync(),
        isNot(contains('\r')),
      );
    });

    test('unattended: no reopening, and the app quits by itself', () async {
      final file = release();

      final start = await installer().install(
        file,
        _entryFor(file, 'linux-x64'),
        mode: InstallMode.onQuit,
      );

      expect(start, InstallStart.started);
      expect(quits, 0);
      expect(started.single.arguments, hasLength(6));
    });

    test('a tarball without the app is refused, nothing left', () async {
      final file = tarball([
        ArchiveFile.bytes('other/tool', utf8.encode('x'))..mode = 0x1ed,
      ]);

      await expectLater(
        installer().install(file, _entryFor(file, 'linux-x64')),
        throwsA(
          isA<UpdateFailure>().having(
            (e) => e.reason,
            'reason',
            contains('no "app"'),
          ),
        ),
      );
      final appFolder = p.dirname(exe);
      expect(Directory(stagedPathFor(appFolder)).existsSync(), isFalse);
      expect(
        Directory('${stagedPathFor(appFolder)}.unpack').existsSync(),
        isFalse,
      );
      expect(started, isEmpty);
    });

    test('a file that is not a .tar.gz is refused', () async {
      final file = File(p.join(updates.path, 'app.AppImage'))
        ..writeAsBytesSync([0x7f, 0x45, 0x4c, 0x46, 1, 2]);

      await expectLater(
        installer().install(file, _entryFor(file, 'linux-x64')),
        throwsA(
          isA<UpdateFailure>().having(
            (e) => e.reason,
            'reason',
            'not a .tar.gz',
          ),
        ),
      );
    });

    test('a changed file never unpacks', () async {
      final file = release();
      final entry = _entryFor(file, 'linux-x64');
      file.writeAsBytesSync([0x1f, 0x8b, 0, 0]);

      await expectLater(
        installer().install(file, entry),
        throwsA(isA<UpdateFailure>()),
      );
      expect(Directory(stagedPathFor(p.dirname(exe))).existsSync(), isFalse);
    });

    test('never a folder of the person\'s own', () async {
      // A flat tarball unpacked straight into Downloads.
      final downloads = Directory(p.join(dir.path, 'home', 'Downloads'))
        ..createSync(recursive: true);
      Directory(p.join(downloads.path, 'lib')).createSync();
      Directory(
        p.join(downloads.path, 'data', 'flutter_assets'),
      ).createSync(recursive: true);
      final inDownloads = p.join(downloads.path, 'app');
      File(inDownloads).writeAsStringSync('old');

      expect(
        await installer(executable: inDownloads).readiness(),
        isA<InstallUnsupported>().having(
          (r) => r.reason,
          'reason',
          contains('own'),
        ),
      );
    });

    test('a folder that is not a Flutter bundle is left alone', () async {
      Directory(p.join(p.dirname(exe), 'data')).deleteSync(recursive: true);

      expect(
        await installer().readiness(),
        isA<InstallUnsupported>().having(
          (r) => r.reason,
          'reason',
          contains('Flutter bundle'),
        ),
      );
    });

    test('anything of the person\'s in the folder stops the swap', () async {
      final notes = File(p.join(p.dirname(exe), 'my notes.txt'))
        ..writeAsStringSync('mine');
      final file = release();

      await expectLater(
        installer().install(file, _entryFor(file, 'linux-x64')),
        throwsA(
          isA<UpdateFailure>().having(
            (e) => e.reason,
            'reason',
            contains('my notes.txt'),
          ),
        ),
      );
      expect(notes.existsSync(), isTrue);
      expect(Directory(stagedPathFor(p.dirname(exe))).existsSync(), isFalse);
      expect(started, isEmpty);
    });

    test('a file the last version had may go; the new list is kept', () async {
      final appFolder = p.dirname(exe);
      File(p.join(appFolder, 'OLD-NOTES.md')).writeAsStringSync('gone next');
      File(
        p.join(appFolder, LinuxFolderInstaller.bundleRecordName),
      ).writeAsStringSync('app\nlib\ndata\nOLD-NOTES.md\n');
      final file = release();

      await installer().install(file, _entryFor(file, 'linux-x64'));

      final record = File(
        p.join(stagedPathFor(appFolder), LinuxFolderInstaller.bundleRecordName),
      ).readAsLinesSync();
      expect(record, ['app', 'data', 'install.sh', 'lib']);
    });

    test('asked twice, one helper, and the staged copy stays', () async {
      final file = release();
      final entry = _entryFor(file, 'linux-x64');

      await installer().install(file, entry);
      final again = await installer().install(
        file,
        entry,
        mode: InstallMode.onQuit,
      );

      expect(again, InstallStart.started);
      expect(started, hasLength(1));
      expect(Directory(stagedPathFor(p.dirname(exe))).existsSync(), isTrue);
    });

    test('the updates folder inside the app\'s folder is refused', () async {
      final inside = Directory(p.join(p.dirname(exe), 'updates'))..createSync();
      final file = release().copySync(p.join(inside.path, 'u.tar.gz'));

      await expectLater(
        installer().install(file, _entryFor(file, 'linux-x64')),
        throwsA(isA<UpdateFailure>()),
      );
      expect(started, isEmpty);
    });

    test('after an install here, the new version still clears up', () async {
      // The swap guard must not outlive the version that asked for it:
      // confirmStarted runs in the new version, and the old folder goes.
      final appFolder = p.dirname(exe);
      final file = release();
      await installer().install(file, _entryFor(file, 'linux-x64'));
      Directory(oldPathFor(appFolder)).createSync();

      await installer().confirmStarted();

      expect(Directory(oldPathFor(appFolder)).existsSync(), isFalse);
      expect(Directory(stagedPathFor(appFolder)).existsSync(), isFalse);
    });

    test('once the new version runs, the old folder goes', () async {
      final appFolder = p.dirname(exe);
      Directory(oldPathFor(appFolder)).createSync();
      File(p.join(oldPathFor(appFolder), 'app')).writeAsStringSync('old');
      final other = Directory(p.join(p.dirname(appFolder), 'settings'))
        ..createSync();

      await installer().confirmStarted();

      expect(Directory(oldPathFor(appFolder)).existsSync(), isFalse);
      expect(other.existsSync(), isTrue);
      expect(File(exe).existsSync(), isTrue);
    });
  });

  group('an AppImage', () {
    late File appImage;

    setUp(() {
      final apps = Directory(p.join(dir.path, 'Applications'))..createSync();
      appImage = File(p.join(apps.path, 'App.AppImage'))
        ..writeAsBytesSync([0x7f, 0x45, 0x4c, 0x46, 0]);
    });

    AppImageInstaller installer({
      Map<String, String>? env,
      bool writable = true,
      String executable = '/tmp/.mount_App/usr/bin/app',
    }) => AppImageInstaller(
      quit: quit,
      executable: executable,
      environment:
          env ??
          {
            'APPIMAGE': appImage.path,
            'APPDIR': '/tmp/.mount_App',
            'ARGV0': 'App.AppImage',
            'OWD': '/home/me',
            'DISPLAY': ':0',
          },
      isWritable: (_) => writable,
      start: start,
      markExecutable: (paths) async => executables.addAll(paths),
      processId: 4242,
    );

    File release() =>
        File(p.join(updates.path, 'App-1.3.0.AppImage'))
          ..writeAsBytesSync([0x7f, 0x45, 0x4c, 0x46, 1, 3]);

    test(
      'another AppImage\'s variables, inherited, are not this app\'s',
      () async {
        // Started from a terminal that is itself an AppImage.
        expect(
          await installer(executable: '/home/me/apps/mine/mine').readiness(),
          isA<InstallUnsupported>(),
        );
        expect(
          runsAsAppImage({
            'APPIMAGE': appImage.path,
            'APPDIR': '/tmp/.mount_App',
          }, '/home/me/apps/mine/mine'),
          isFalse,
        );
        expect(
          runsAsAppImage({
            'APPIMAGE': appImage.path,
            'APPDIR': '/tmp/.mount_App',
          }, '/tmp/.mount_App/usr/bin/app'),
          isTrue,
        );
      },
    );

    test('ready only when run as an AppImage that can be replaced', () async {
      expect(await installer().readiness(), isA<InstallReady>());
      expect(
        await installer(env: const {}).readiness(),
        isA<InstallUnsupported>(),
      );
      expect(
        await installer(writable: false).readiness(),
        isA<InstallUnsupported>(),
      );
    });

    test('staged beside it, executable, swapped outside its runtime', () async {
      final file = release();

      final start = await installer().install(
        file,
        _entryFor(file, 'linux-x64-appimage'),
      );

      expect(start, InstallStart.quitting);
      final staged = stagedPathFor(appImage.path);
      expect(File(staged).readAsBytesSync(), [0x7f, 0x45, 0x4c, 0x46, 1, 3]);
      expect(executables, [staged]);
      final helper = started.single;
      expect(helper.arguments.sublist(2, 5), [
        appImage.path,
        staged,
        oldPathFor(appImage.path),
      ]);
      expect(helper.arguments.last, appImage.path);
      // The new image sets its own runtime variables.
      expect(helper.environment, {'DISPLAY': ':0'});
    });

    test('a tarball is never swapped in for an AppImage', () async {
      final file = File(p.join(updates.path, 'app.tar.gz'))
        ..writeAsBytesSync([0x1f, 0x8b, 0, 0]);

      await expectLater(
        installer().install(file, _entryFor(file, 'linux-x64-appimage')),
        throwsA(
          isA<UpdateFailure>().having(
            (e) => e.reason,
            'reason',
            'not an AppImage',
          ),
        ),
      );
    });

    test('AppImage installs read their own targets', () {
      expect(appImageTargets(['linux-x64']), ['linux-x64-appimage']);
      expect(appImageTargets(['windows-x64']), isEmpty);
    });
  });
}
