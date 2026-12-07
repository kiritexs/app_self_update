import 'dart:convert';
import 'dart:io';

import 'package:app_self_update/core.dart';
import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

ArchiveFile _file(String name, String text, {int mode = 0x1a4}) =>
    ArchiveFile.bytes(name, utf8.encode(text))..mode = mode;

void main() {
  late Directory dir;
  late List<String> executables;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('asu-tar-');
    executables = [];
  });
  tearDown(() => dir.deleteSync(recursive: true));

  File tarball(List<ArchiveFile> files) {
    final archive = Archive();
    files.forEach(archive.add);
    final bytes = const GZipEncoder().encodeBytes(
      TarEncoder().encodeBytes(archive),
    );
    return File(p.join(dir.path, 'release.tar.gz'))..writeAsBytesSync(bytes);
  }

  Future<void> unpack(File file, {int maxBytes = 4 << 30}) => unpackTarGz(
    file,
    Directory(p.join(dir.path, 'out')),
    maxBytes: maxBytes,
    markExecutable: (paths) async => executables.addAll(paths),
  );

  Matcher refused(String reason) => throwsA(
    isA<TarballRefused>().having((e) => e.reason, 'reason', contains(reason)),
  );

  test('a Flutter bundle unpacks with its executable marked', () async {
    await unpack(
      tarball([
        ArchiveFile.directory('app-1.2.0/'),
        _file('app-1.2.0/app', 'binary', mode: 0x1ed),
        _file('app-1.2.0/lib/libapp.so', 'lib'),
        _file('app-1.2.0/data/flutter_assets/AssetManifest.json', '{}'),
      ]),
    );

    final out = p.join(dir.path, 'out', 'app-1.2.0');
    expect(File(p.join(out, 'app')).readAsStringSync(), 'binary');
    expect(File(p.join(out, 'lib', 'libapp.so')).existsSync(), isTrue);
    expect(executables, [p.join(out, 'app')]);
    // The intermediate .tar is gone.
    expect(File(p.join(dir.path, 'out.tar')).existsSync(), isFalse);
  });

  test('nothing is written for a tarball that is refused', () async {
    await expectLater(
      unpack(tarball([_file('ok.txt', 'fine'), _file('../evil', 'x')])),
      refused('".."'),
    );
    expect(Directory(p.join(dir.path, 'out')).existsSync(), isFalse);
  });

  test('absolute paths are refused', () async {
    await expectLater(
      unpack(tarball([_file('/etc/evil', 'x')])),
      refused('absolute'),
    );
  });

  test('a link leading outside is refused, one inside is fine', () {
    expect(
      () => checkEntries([
        ArchiveFile.symlink('app/lib/x.so', '../../../etc/passwd'),
      ]),
      throwsA(isA<TarballRefused>()),
    );
    expect(
      () => checkEntries([ArchiveFile.symlink('app/x', '/etc/passwd')]),
      throwsA(isA<TarballRefused>()),
    );
    // A chain that only leads outside on disk: refused too.
    expect(
      () => checkEntries([
        ArchiveFile.symlink('app/sub/up', '..'),
        ArchiveFile.symlink('app/sub/esc', 'up/../..'),
      ]),
      throwsA(isA<TarballRefused>()),
    );
    final ok = checkEntries([
      ArchiveFile.symlink('app/lib/libx.so', 'libx.so.1'),
    ]);
    expect(ok.single.link, 'libx.so.1');
  });

  test('a hard link is refused', () {
    final hard = ArchiveFile.symlink('app/b', 'app/a')..isHardLink = true;
    expect(() => checkEntries([hard]), throwsA(isA<TarballRefused>()));
  });

  test('nothing is written through a link the tarball made', () {
    expect(
      () => checkEntries([
        ArchiveFile.symlink('app/lib', '.'),
        _file('app/lib/evil', 'x'),
      ]),
      throwsA(
        isA<TarballRefused>().having(
          (e) => e.reason,
          'reason',
          contains('through a link'),
        ),
      ),
    );
  });

  test('too many bytes are refused', () async {
    await expectLater(
      unpack(tarball([_file('a', 'x' * 100)]), maxBytes: 50),
      refused('bytes'),
    );
  });

  test('something that is not a tarball is refused', () async {
    final file = File(p.join(dir.path, 'junk.tar.gz'))
      ..writeAsBytesSync([0x1f, 0x8b, 1, 2, 3, 4]);
    await expectLater(unpack(file), throwsA(isA<TarballRefused>()));
  });

  test('a target that exists already is never written into', () async {
    Directory(p.join(dir.path, 'out')).createSync();
    await expectLater(unpack(tarball([_file('a', 'x')])), refused('exists'));
  });
}
