import 'dart:convert';
import 'dart:io';

import 'package:app_self_update/core.dart';
import 'package:flutter_test/flutter_test.dart';

// Light settings keep the tests quick; the format is the same.
const _light = KeyProtection(
  memoryKiB: 8 * 1024,
  iterations: 1,
  parallelism: 1,
);

void main() {
  late SigningKey key;
  late String publicKey;

  setUpAll(() async {
    key = await SigningKey.generate();
    publicKey = await key.publicKey();
  });

  test('a protected key opens with its passphrase only', () async {
    final text = await key.export(
      passphrase: 'correct horse battery',
      protection: _light,
    );

    expect(SigningKey.isProtected(text), isTrue);
    expect(text, isNot(contains(await key.export())), reason: 'no seed');
    final opened = await SigningKey.parse(
      text,
      passphrase: 'correct horse battery',
    );
    expect(await opened.publicKey(), publicKey);
    await expectLater(
      SigningKey.parse(text, passphrase: 'wrong horse battery'),
      throwsA(isA<WrongPassphrase>()),
    );
    await expectLater(
      SigningKey.parse(text),
      throwsA(isA<PassphraseRequired>()),
    );
  });

  test('two exports never share a salt or nonce', () async {
    final a = jsonDecode(
      await key.export(passphrase: 'same passphrase', protection: _light),
    );
    final b = jsonDecode(
      await key.export(passphrase: 'same passphrase', protection: _light),
    );

    expect(a['kdf']['salt'], isNot(b['kdf']['salt']));
    expect(a['cipher']['nonce'], isNot(b['cipher']['nonce']));
    expect(a['sealedSeed'], isNot(b['sealedSeed']));
  });

  test('changed settings or public key fail like a wrong passphrase', () async {
    final json =
        jsonDecode(
              await key.export(passphrase: 'a passphrase', protection: _light),
            )
            as Map<String, dynamic>;
    final other = await SigningKey.generate();

    for (final change in <void Function(Map<String, dynamic>)>[
      (j) => j['kdf']['iterations'] = 2,
      (j) => j['kdf']['parallelism'] = 2,
      (j) => j['kdf']['salt'] = base64.encode(List.filled(16, 1)),
      (j) => j['cipher']['nonce'] = base64.encode(List.filled(24, 1)),
    ]) {
      final copy = jsonDecode(jsonEncode(json)) as Map<String, dynamic>;
      change(copy);
      await expectLater(
        SigningKey.parse(jsonEncode(copy), passphrase: 'a passphrase'),
        throwsA(isA<WrongPassphrase>()),
      );
    }
    final swapped = jsonDecode(jsonEncode(json)) as Map<String, dynamic>
      ..['publicKey'] = await other.publicKey();
    await expectLater(
      SigningKey.parse(jsonEncode(swapped), passphrase: 'a passphrase'),
      throwsA(isA<WrongPassphrase>()),
    );
  });

  test(
    'a file asking for absurd settings is refused before deriving',
    () async {
      final json =
          jsonDecode(
                await key.export(
                  passphrase: 'a passphrase',
                  protection: _light,
                ),
              )
              as Map<String, dynamic>;
      json['kdf']['memoryKiB'] = 64 * 1024 * 1024; // 64 GiB

      final sw = Stopwatch()..start();
      await expectLater(
        SigningKey.parse(jsonEncode(json), passphrase: 'a passphrase'),
        throwsA(isA<FormatException>()),
      );
      expect(sw.elapsed, lessThan(const Duration(seconds: 1)));
      expect(
        () => key.export(
          passphrase: 'x',
          protection: const KeyProtection(
            memoryKiB: 1,
            iterations: 1,
            parallelism: 1,
          ),
        ),
        throwsArgumentError,
      );
    },
  );

  test('a plain key still reads, and read() takes a passphrase', () async {
    final dir = await Directory.systemTemp.createTemp('key-');
    addTearDown(() => dir.delete(recursive: true));
    final plain = File('${dir.path}/plain.key')
      ..writeAsStringSync(await key.export());
    final protected = File('${dir.path}/protected.key')
      ..writeAsStringSync(
        await key.export(passphrase: 'open sesame!', protection: _light),
      );

    expect(SigningKey.isProtected(plain.readAsStringSync()), isFalse);
    expect(await (await SigningKey.read(plain.path)).publicKey(), publicKey);
    expect(
      await (await SigningKey.read(
        protected.path,
        passphrase: 'open sesame!',
      )).publicKey(),
      publicKey,
    );
  });

  test('not a key file at all', () async {
    for (final text in ['{}', '{"format": "other"}', '{not json']) {
      await expectLater(
        SigningKey.parse(text, passphrase: 'x'),
        throwsA(isA<FormatException>()),
        reason: text,
      );
    }
  });

  group('the signing tool', () {
    late Directory dir;
    setUp(() async => dir = await Directory.systemTemp.createTemp('cli-'));
    tearDown(() => dir.delete(recursive: true));

    Future<ProcessResult> sign(
      List<String> args, {
      String? passphrase,
      String? newPassphrase,
    }) => Process.run(
      'dart',
      ['run', 'bin/sign.dart', ...args],
      environment: {
        'APP_SELF_UPDATE_KEY_PASSPHRASE': ?passphrase,
        'APP_SELF_UPDATE_NEW_KEY_PASSPHRASE': ?newPassphrase,
      },
      runInShell: Platform.isWindows,
    );

    test('new-key protects the key; signing needs the passphrase', () async {
      final keyPath = '${dir.path}/main.key';
      final installer = File('${dir.path}/App-1.0.0.exe')
        ..writeAsBytesSync(List.generate(300, (i) => i % 256));

      final made = await sign([
        'new-key',
        '--key',
        keyPath,
      ], passphrase: 'a long test passphrase');
      expect(made.exitCode, 0, reason: '${made.stderr}');
      expect(SigningKey.isProtected(File(keyPath).readAsStringSync()), isTrue);

      final args = [
        'sign',
        '--key',
        keyPath,
        '--app',
        'my_app',
        '--version',
        '1.0.0',
        '--manifest',
        '${dir.path}/release.json',
        '--file',
        'windows-x64=${installer.path}',
      ];
      final wrong = await sign(args, passphrase: 'not the passphrase');
      expect(wrong.exitCode, 1);
      expect('${wrong.stderr}', contains('Wrong passphrase'));

      final right = await sign(args, passphrase: 'a long test passphrase');
      expect(right.exitCode, 0, reason: '${right.stderr}');
      expect(File('${dir.path}/release.json').existsSync(), isTrue);
    }, timeout: const Timeout(Duration(minutes: 3)));

    test(
      'without a terminal or the variable it stops instead of assuming none',
      () async {
        final made = await sign(['new-key', '--key', '${dir.path}/k.key']);

        expect(made.exitCode, 1);
        expect('${made.stderr}', contains('APP_SELF_UPDATE_KEY_PASSPHRASE'));
        expect(File('${dir.path}/k.key').existsSync(), isFalse);
      },
      timeout: const Timeout(Duration(minutes: 3)),
    );

    test(
      'passphrase adds one to a plain key, and --no-passphrase is explicit',
      () async {
        final keyPath = '${dir.path}/old.key';
        final plain = await sign([
          'new-key',
          '--key',
          keyPath,
          '--no-passphrase',
        ]);
        expect(plain.exitCode, 0, reason: '${plain.stderr}');
        expect(
          SigningKey.isProtected(File(keyPath).readAsStringSync()),
          isFalse,
        );
        final before = await (await SigningKey.read(keyPath)).publicKey();

        final added = await sign([
          'passphrase',
          '--key',
          keyPath,
        ], newPassphrase: 'now protected!');
        expect(added.exitCode, 0, reason: '${added.stderr}');

        final text = File(keyPath).readAsStringSync();
        expect(SigningKey.isProtected(text), isTrue);
        final after = await SigningKey.parse(
          text,
          passphrase: 'now protected!',
        );
        expect(await after.publicKey(), before, reason: 'the same key');
      },
      timeout: const Timeout(Duration(minutes: 3)),
    );

    test('passphrase never takes the new one from the variable that opened the '
        'key', () async {
      final keyPath = '${dir.path}/k.key';
      final made = await sign([
        'new-key',
        '--key',
        keyPath,
      ], passphrase: 'first passphrase');
      expect(made.exitCode, 0, reason: '${made.stderr}');

      final changed = await sign([
        'passphrase',
        '--key',
        keyPath,
      ], passphrase: 'first passphrase');

      expect(changed.exitCode, 1);
      expect(
        '${changed.stderr}',
        contains('APP_SELF_UPDATE_NEW_KEY_PASSPHRASE'),
      );
      expect(File('$keyPath.new').existsSync(), isFalse);
    }, timeout: const Timeout(Duration(minutes: 3)));

    test('a new passphrase is long enough and plain ASCII', () async {
      final short = await sign([
        'new-key',
        '--key',
        '${dir.path}/a.key',
      ], passphrase: 'short');
      expect(short.exitCode, 1);
      expect('${short.stderr}', contains('8 characters'));

      final arabic = await sign(
        ['new-key', '--key', '${dir.path}/b.key'],
        passphrase:
            '\u0643\u0644\u0645\u0629 \u0645\u0631\u0648\u0631 \u0637\u0648\u064a\u0644\u0629 \u062c\u062f\u0627',
      );
      expect(arabic.exitCode, 1);
      expect('${arabic.stderr}', contains('English keyboard'));
      expect(File('${dir.path}/a.key').existsSync(), isFalse);
      expect(File('${dir.path}/b.key').existsSync(), isFalse);
    }, timeout: const Timeout(Duration(minutes: 3)));
  });
}
