import 'dart:convert';

import 'package:app_self_update/core.dart';
import 'package:flutter_test/flutter_test.dart';

final _sha = 'a' * 64;
final _signature = base64.encode(List.filled(64, 7));

Map<String, Object?> _entry({
  Object? name = 'App-Setup-1.3.0.exe',
  Object? sha,
  Object? size = 1000,
  Object? signature,
  Object? mirrors,
}) => {
  'name': name,
  'sha256': sha ?? _sha,
  'size': size,
  'signature': signature ?? _signature,
  'mirrors': ?mirrors,
};

void main() {
  test('a well-formed manifest reads', () {
    final manifest = ReleaseManifest.fromJson({
      'schema': 1,
      'keyId': 'main',
      'files': {'windows-x64': _entry()},
    })!;

    expect(manifest.keyId, 'main');
    final file = manifest.files['windows-x64']!;
    expect(file.name, 'App-Setup-1.3.0.exe');
    expect(file.size, 1000);
    expect(file.signature, hasLength(64));
  });

  test('an unknown schema or a non-object is not a manifest', () {
    expect(ReleaseManifest.fromJson({'schema': 2, 'files': {}}), isNull);
    expect(ReleaseManifest.fromJson({'files': {}}), isNull);
    expect(ReleaseManifest.fromJson([1, 2]), isNull);
    expect(ReleaseManifest.parse('not json'), isNull);
  });

  test('a half-right file entry is left out, the rest kept', () {
    final manifest = ReleaseManifest.fromJson({
      'schema': 1,
      'files': {
        'windows-x64': _entry(),
        'linux-x64': _entry(sha: 'ABC'),
        'macos-universal': _entry(size: 0),
        'windows-arm64': _entry(signature: base64.encode([1, 2, 3])),
        'linux-arm64': _entry(name: '../evil'),
        'Bad Target': _entry(),
      },
    })!;

    expect(manifest.files.keys, ['windows-x64']);
  });

  test("the notes lose the gate's marker; release.json's extra keys are "
      'ignored', () {
    final manifest = ReleaseManifest.fromJson({
      'schema': 1,
      'minimumVersion': '9.0.0',
      'files': {'windows-x64': _entry()},
    })!;
    final release = manifest.toRelease(
      version: '1.3.0',
      assets: {'App-Setup-1.3.0.exe': Uri.parse('https://github.com/a.exe')},
      notes:
          'New reciters.\n\n'
          '<!-- update: {"minimumVersion": "1.2.0", "message": "Fix"} -->',
    );

    expect(release.notes, 'New reciters.');
    expect(release.files.keys, ['windows-x64']);
  });

  test('mirrors: https only, no repeats, three at most', () {
    final manifest = ReleaseManifest.fromJson({
      'schema': 1,
      'files': {
        'windows-x64': _entry(
          mirrors: [
            'http://insecure.example/a',
            'https://m1.example/a',
            'https://m1.example/a',
            'https://m2.example/a',
            'https://m3.example/a',
            'https://m4.example/a',
          ],
        ),
      },
    })!;

    expect(manifest.files['windows-x64']!.mirrors.map((m) => m.host), [
      'm1.example',
      'm2.example',
      'm3.example',
    ]);
  });

  test('file names: plain and safe only', () {
    for (final good in [
      'MyApp-Setup-1.3.0.exe',
      'my_app-1.3.0-linux-x64.tar.gz',
      'My App 1.3.0.dmg',
    ]) {
      expect(isValidFileName(good), isTrue, reason: good);
    }
    for (final bad in [
      '',
      '.hidden',
      '../evil.exe',
      r'dir\evil.exe',
      'a:stream.exe',
      'NUL',
      'con.txt',
      'Com1.exe',
      'a*.exe',
      '[x].exe',
      'a,b.exe',
      'tab\there.exe',
      'trailing.',
      'trailing ',
    ]) {
      expect(isValidFileName(bad), isFalse, reason: bad);
    }
  });

  test('targets: lowercase letters and digits joined by - or _', () {
    expect(isValidTarget('windows-x64'), isTrue);
    expect(isValidTarget('android-arm64-v8a'), isTrue);
    expect(isValidTarget('android-x86_64'), isTrue);
    expect(isValidTarget('Windows-x64'), isFalse);
    expect(isValidTarget('windows x64'), isFalse);
    expect(isValidTarget('-x64'), isFalse);
  });

  test('toRelease takes each address from the assets, by file name', () {
    final manifest = ReleaseManifest.fromJson({
      'schema': 1,
      'files': {
        'windows-x64': _entry(),
        'linux-x64': _entry(name: 'app-linux.tar.gz'),
      },
    })!;
    final release = manifest.toRelease(
      version: '1.3.0',
      assets: {
        'App-Setup-1.3.0.exe': Uri.parse('https://github.com/o/r/a.exe'),
      },
    );

    expect(release.files.keys, ['windows-x64']);
    expect(release.files['windows-x64']!.url.path, '/o/r/a.exe');
  });

  test('a manifest written and read back is the same', () {
    final manifest = ReleaseManifest.fromJson({
      'schema': 1,
      'keyId': 'main',
      'files': {'windows-x64': _entry()},
    })!;
    final again = ReleaseManifest.fromJson(
      jsonDecode(jsonEncode(manifest.toJson())),
    )!;

    expect(again.keyId, 'main');
    expect(again.files['windows-x64']!.sha256, _sha);
    expect(again.files['windows-x64']!.signature, List.filled(64, 7));
  });
}
