import 'dart:io';

import 'package:app_self_update/core.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory dir;
  late FileRecoveryStore store;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('asu-recovery-');
    store = FileRecoveryStore(File('${dir.path}/pending.json'));
  });
  tearDown(() => dir.delete(recursive: true));

  test('nothing pending: nothing to report', () async {
    expect(
      await checkAfterStart(store, currentVersion: '1.2.0'),
      isA<StartNothing>(),
    );
  });

  test('the new version runs: installed, and the note is gone', () async {
    await recordInstall(store, version: '1.3.0', target: 'windows-x64');

    final check = await checkAfterStart(store, currentVersion: '1.3.0');

    expect(check, isA<StartInstalled>());
    expect((check as StartInstalled).version, '1.3.0');
    expect(await store.load(), isNull);
  });

  test('a newer version than pending counts as installed too', () async {
    await recordInstall(store, version: '1.3.0', target: 'windows-x64');

    expect(
      await checkAfterStart(store, currentVersion: '1.4.0'),
      isA<StartInstalled>(),
    );
  });

  test('still the old version: failed once, then quiet', () async {
    await recordInstall(store, version: '1.3.0', target: 'windows-x64');

    final first = await checkAfterStart(store, currentVersion: '1.2.0');
    expect(first, isA<StartFailed>());
    expect((first as StartFailed).pending.attempts, 1);

    expect(
      await checkAfterStart(store, currentVersion: '1.2.0'),
      isA<StartNothing>(),
    );
  });

  test('attempts count per version, and a new try reports again', () async {
    await recordInstall(store, version: '1.3.0', target: 'windows-x64');
    await checkAfterStart(store, currentVersion: '1.2.0');
    final second = await recordInstall(
      store,
      version: '1.3.0',
      target: 'windows-x64',
    );
    expect(second.attempts, 2);
    expect(second.reported, isFalse);

    final check = await checkAfterStart(store, currentVersion: '1.2.0');
    expect((check as StartFailed).pending.attempts, 2);

    final other = await recordInstall(
      store,
      version: '1.4.0',
      target: 'windows-x64',
    );
    expect(other.attempts, 1);
  });

  test('an unreadable running version tells nothing', () async {
    await recordInstall(store, version: '1.3.0', target: 'windows-x64');

    expect(
      await checkAfterStart(store, currentVersion: 'dev'),
      isA<StartNothing>(),
    );
    expect(await store.load(), isNotNull);
  });

  test('a broken or half-written file reads as none', () async {
    File('${dir.path}/pending.json').writeAsStringSync('{not json');
    expect(await store.load(), isNull);

    File('${dir.path}/pending.json').writeAsStringSync(
      '{"version": "1.3.0", "target": "x", "attempts": 0, "at": "2026"}',
    );
    expect(await store.load(), isNull);
  });

  test('saved and read back the same; clear removes it', () async {
    final pending = await recordInstall(
      store,
      version: '1.3.0',
      target: 'linux-x64',
      now: DateTime.utc(2026, 11, 29, 12),
    );

    expect(await store.load(), pending);
    await store.clear();
    expect(await store.load(), isNull);
    expect(File('${dir.path}/pending.json.tmp').existsSync(), isFalse);
  });

  test('the start results say what they are in a log', () {
    final pending = PendingInstall(
      version: '1.3.0',
      target: 'windows-x64',
      attempts: 2,
      at: DateTime.utc(2026, 11, 30, 12),
      fileName: 'App-Setup.exe',
    );

    expect(const StartNothing().toString(), 'StartNothing()');
    expect(const StartInstalled('1.3.0').toString(), 'StartInstalled(1.3.0)');
    expect(
      StartFailed(pending).toString(),
      'StartFailed(PendingInstall(1.3.0, windows-x64, attempt 2, '
      '2026-11-30T12:00:00.000Z, App-Setup.exe))',
    );
  });
}
