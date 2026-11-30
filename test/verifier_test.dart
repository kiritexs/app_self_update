import 'dart:convert';
import 'dart:io';

import 'package:app_self_update/core.dart';
import 'package:flutter_test/flutter_test.dart';

UpdateRelease _release(UpdateFile file, {String version = '1.3.0'}) =>
    UpdateRelease(version: version, files: {file.target: file});

Future<UpdateFile> _signed(
  SigningKey key, {
  String app = 'my_app',
  String target = 'windows-x64',
  String version = '1.3.0',
}) async {
  final dir = await Directory.systemTemp.createTemp('dsu-verify-');
  addTearDown(() => dir.delete(recursive: true));
  final file = File('${dir.path}/App-Setup.exe')..writeAsBytesSync([1, 2, 3]);
  final entry = await signFile(
    key: key,
    message: appReleaseMessage(app),
    target: target,
    version: version,
    file: file,
  );
  return UpdateFile(
    target: target,
    name: entry.name,
    url: Uri.parse('https://example.com/App-Setup.exe'),
    sha256: entry.sha256,
    size: entry.size,
    signature: entry.signature,
  );
}

void main() {
  test('a file signed by the app key verifies', () async {
    final key = await SigningKey.generate();
    final verifier = Ed25519Verifier.forApp(
      'my_app',
      publicKeys: [await key.publicKey()],
    );
    final file = await _signed(key);

    expect(await verifier.verify(_release(file), file), isTrue);
  });

  test('any of the app keys verifies (a main and a backup)', () async {
    final main = await SigningKey.generate();
    final backup = await SigningKey.generate();
    final verifier = Ed25519Verifier.forApp(
      'my_app',
      publicKeys: [await main.publicKey(), await backup.publicKey()],
    );
    final file = await _signed(backup);

    expect(await verifier.verify(_release(file), file), isTrue);
  });

  test('another key, another app, version, target or size fails', () async {
    final key = await SigningKey.generate();
    final other = await SigningKey.generate();
    final verifier = Ed25519Verifier.forApp(
      'my_app',
      publicKeys: [await key.publicKey()],
    );

    final byOther = await _signed(other);
    expect(await verifier.verify(_release(byOther), byOther), isFalse);

    final otherApp = await _signed(key, app: 'other_app');
    expect(await verifier.verify(_release(otherApp), otherApp), isFalse);

    final file = await _signed(key);
    expect(
      await verifier.verify(_release(file, version: '9.9.9'), file),
      isFalse,
    );
    final moved = UpdateFile(
      target: 'linux-x64',
      name: file.name,
      url: file.url,
      sha256: file.sha256,
      size: file.size,
      signature: file.signature,
    );
    expect(await verifier.verify(_release(moved), moved), isFalse);
    final bigger = UpdateFile(
      target: file.target,
      name: file.name,
      url: file.url,
      sha256: file.sha256,
      size: file.size + 1,
      signature: file.signature,
    );
    expect(await verifier.verify(_release(bigger), bigger), isFalse);
  });

  test('an unsigned file fails the Ed25519 verifier', () async {
    final key = await SigningKey.generate();
    final verifier = Ed25519Verifier.forApp(
      'my_app',
      publicKeys: [await key.publicKey()],
    );
    final file = UpdateFile(
      target: 'windows-x64',
      name: 'a.exe',
      url: Uri.parse('https://example.com/a.exe'),
      sha256: 'a' * 64,
      size: 3,
    );

    expect(await verifier.verify(_release(file), file), isFalse);
    expect(await const HashOnlyVerifier().verify(_release(file), file), isTrue);
  });

  test('no valid public key trusts nothing: it throws at once', () {
    expect(
      () => Ed25519Verifier.forApp('my_app', publicKeys: ['not base64!']),
      throwsArgumentError,
    );
    expect(
      () => Ed25519Verifier.forApp(
        'my_app',
        publicKeys: [base64.encode(List.filled(16, 1))],
      ),
      throwsArgumentError,
    );
  });

  test('the signed message is exactly the documented bytes', () {
    // <appId>-release:v1, then the target, version, SHA-256 and size, one
    // per line, no newline at the end: an app with an existing scheme in
    // this shape verifies unchanged.
    final bytes = appReleaseMessage('example')(
      target: 'windows',
      version: '1.2.9',
      sha256: 'b' * 64,
      size: 23456789,
    );

    expect(
      utf8.decode(bytes),
      'example-release:v1\nwindows\n1.2.9\n${'b' * 64}\n23456789',
    );
  });

  test('an app id must be lowercase letters and digits', () {
    expect(() => appReleaseMessage('My App'), throwsArgumentError);
    expect(() => appReleaseMessage(''), throwsArgumentError);
    expect(appReleaseMessage('com.example.app'), isNotNull);
  });

  test('a key seed round-trips to the same public key', () async {
    final key = await SigningKey.generate();
    final seed = await key.export();
    final again = await SigningKey.fromSeed(seed);

    expect(await again.publicKey(), await key.publicKey());
    expect(
      () => SigningKey.fromSeed(base64.encode([1, 2])),
      throwsFormatException,
    );
  });
}
