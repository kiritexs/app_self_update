import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:app_self_update/app_self_update.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

final _installer = List.generate(5000, (i) => (i * 3) % 256);

class _Feed implements ReleaseSource {
  _Feed(this.releases);

  final List<UpdateRelease> releases;

  /// The list can't be read, as when offline.
  var offline = false;

  @override
  Future<List<ReleaseListing>> list() async => offline
      ? throw const UpdateFailure(UpdateStage.check, 'offline')
      : [
          for (final release in releases)
            ReleaseListing(version: release.version, load: () async => release),
        ];
}

/// Writes the installer's bytes, or answers [end].
class _Downloader implements ReleaseDownloader {
  _Downloader({this.end = DownloadEnd.completed});

  final DownloadEnd end;
  var calls = 0;
  var cancelled = false;

  @override
  Future<DownloadAttempt> download({
    required Uri url,
    required String path,
    required int expectedSize,
    required String expectedSha256,
    List<Uri> mirrors = const [],
    void Function(int got, int total)? onProgress,
  }) async {
    calls++;
    if (end == DownloadEnd.completed) {
      File(path).writeAsBytesSync(_installer);
      onProgress?.call(_installer.length, _installer.length);
    }
    return DownloadAttempt(end);
  }

  @override
  Future<void> cancelAll() async => cancelled = true;
}

class _Installer implements UpdateInstaller {
  _Installer({
    this.ready = const InstallReady(),
    this.fails = false,
    this.crashes = false,
  });

  InstallReadiness ready;
  final bool fails;

  /// Throws something other than an UpdateFailure, as if after starting.
  final bool crashes;
  final installs = <(String, InstallMode)>[];
  var confirmed = 0;

  @override
  Future<InstallReadiness> readiness() async => ready;

  @override
  Future<bool> openSettings() async => true;

  @override
  Future<InstallStart> install(
    File file,
    UpdateFile entry, {
    InstallMode mode = InstallMode.now,
  }) async {
    if (crashes) throw StateError("crashed after starting");
    if (fails) {
      throw const UpdateFailure(UpdateStage.install, "couldn't start");
    }
    installs.add((file.path, mode));
    return mode == InstallMode.now
        ? InstallStart.quitting
        : InstallStart.started;
  }

  @override
  Future<bool> reopenPending() async => false;

  /// What the installer reports back (Android's, say).
  final outcomes = StreamController<InstallResult>.broadcast();

  @override
  Stream<InstallResult> get results => outcomes.stream;

  @override
  Future<void> confirmStarted() async => confirmed++;
}

class _MemoryStore implements UpdateRecoveryStore {
  PendingInstall? pending;

  @override
  Future<PendingInstall?> load() async => pending;

  @override
  Future<void> save(PendingInstall value) async => pending = value;

  @override
  Future<void> clear() async => pending = null;
}

Matcher _stage(UpdateStage stage) =>
    throwsA(isA<UpdateFailure>().having((e) => e.stage, 'stage', stage));

void main() {
  late Directory dir;
  late SigningKey key;
  late String publicKey;
  late UpdateRelease release;
  late _MemoryStore store;

  setUpAll(() async {
    key = await SigningKey.generate();
    publicKey = await key.publicKey();
  });

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('asu-facade-');
    store = _MemoryStore();
    final source = File('${dir.path}/App-Setup-1.3.0.exe')
      ..writeAsBytesSync(_installer);
    final entry = await signFile(
      key: key,
      message: appReleaseMessage('my_app'),
      target: 'windows-x64',
      version: '1.3.0',
      file: source,
    );
    release = ReleaseManifest(files: {'windows-x64': entry}).toRelease(
      version: '1.3.0',
      assets: {entry.name: Uri.parse('https://github.com/me/app/x.exe')},
      page: Uri.parse('https://github.com/me/app/releases/tag/v1.3.0'),
    );
  });
  tearDown(() => dir.delete(recursive: true));

  AppSelfUpdate updater({
    String current = '1.2.0',
    List<String>? keys,
    _Installer? installer,
    _Downloader? downloader,
    List<UpdateRelease>? releases,
    void Function(String)? log,
  }) => AppSelfUpdate(
    source: _Feed(releases ?? [release]),
    appId: 'my_app',
    publicKeys: keys ?? [publicKey],
    currentVersion: current,
    quit: () async {},
    targets: const ['windows-x64'],
    installer: installer ?? _Installer(),
    downloader: downloader ?? _Downloader(),
    folder: Directory('${dir.path}/updates'),
    recovery: store,
    log: log,
  );

  test('the whole flow: check, download, install, then confirm', () async {
    final installer = _Installer();
    final app = updater(installer: installer);

    final update = await app.check();
    expect(update!.release.version, '1.3.0');

    final file = await app.download(update);
    expect(file.readAsBytesSync(), _installer);
    expect(file.parent.path, endsWith('updates'));

    final start = await app.install(update, file);
    expect(start, InstallStart.quitting);
    expect(installer.installs.single.$1, file.path);
    expect(store.pending!.version, '1.3.0');

    // The next start runs the new version.
    final restarted = updater(current: '1.3.0', installer: installer);
    final check = await restarted.confirmStart();
    expect(check, isA<StartInstalled>());
    expect(installer.confirmed, 1);
    expect(store.pending, isNull);
    // The downloaded installer goes once the new version has started.
    expect(file.existsSync(), isFalse);
  });

  test('a failed start keeps the download for a manual install', () async {
    final installer = _Installer();
    final app = updater(installer: installer);
    final update = (await app.check())!;
    final file = await app.download(update);
    await app.install(update, file);
    final recoveryFile = File('${dir.path}/updates/pending-install.json')
      ..writeAsStringSync('{}');

    // Still the old version at the next start: the install didn't land.
    final check = await updater(installer: installer).confirmStart();

    expect(check, isNot(isA<StartInstalled>()));
    expect(file.existsSync(), isTrue);
    expect(recoveryFile.existsSync(), isTrue);
  });

  test('install on quit passes its mode to the installer', () async {
    final installer = _Installer();
    final app = updater(installer: installer);
    final update = (await app.check())!;

    final start = await app.install(
      update,
      await app.download(update),
      mode: InstallMode.onQuit,
    );

    expect(start, InstallStart.started);
    expect(installer.installs.single.$2, InstallMode.onQuit);
  });

  test('nothing to offer: up to date, or an unreadable version', () async {
    expect(await updater(current: '1.3.0').check(), isNull);
    expect(await updater(current: 'dev').check(), isNull);
  });

  test('no valid public key: the updater refuses to exist', () {
    expect(() => updater(keys: ['nope']), throwsArgumentError);
  });

  test('a release signed by another key never downloads', () async {
    final other = await SigningKey.generate();
    final downloader = _Downloader();
    final app = AppSelfUpdate(
      source: _Feed([release]),
      appId: 'my_app',
      publicKeys: [await other.publicKey()],
      currentVersion: '1.2.0',
      quit: () async {},
      targets: const ['windows-x64'],
      installer: _Installer(),
      downloader: downloader,
      folder: Directory('${dir.path}/updates'),
      recovery: store,
    );

    // check() never offers it (its own test below), so the choice comes
    // from elsewhere: download checks the signature again regardless.
    final update = UpdateChoice(
      release,
      release.fileFor(const ['windows-x64'])!,
    );
    await expectLater(app.download(update), _stage(UpdateStage.signature));
    expect(downloader.calls, 0);
  });

  test('download failures carry their stage', () async {
    final app = updater(downloader: _Downloader(end: DownloadEnd.diskFull));
    final update = (await app.check())!;

    await expectLater(app.download(update), _stage(UpdateStage.space));
  });

  test('an install that cannot happen says why and notes nothing', () async {
    final app = updater(
      installer: _Installer(ready: const InstallUnsupported('store')),
    );
    final update = (await app.check())!;
    final file = await app.download(update);

    await expectLater(
      app.install(update, file),
      _stage(UpdateStage.unsupported),
    );
    expect(store.pending, isNull);

    final permission = updater(
      installer: _Installer(ready: const InstallNeedsPermission()),
    );
    await expectLater(
      permission.install(update, file),
      _stage(UpdateStage.permission),
    );
  });

  test('an installer that fails to start leaves no pending note', () async {
    final app = updater(installer: _Installer(fails: true));
    final update = (await app.check())!;
    final file = await app.download(update);

    await expectLater(app.install(update, file), _stage(UpdateStage.install));
    expect(store.pending, isNull);
  });

  test('an install that did not land is reported at the next start', () async {
    final installer = _Installer();
    final app = updater(installer: installer);
    final update = (await app.check())!;
    await app.install(update, await app.download(update));

    // Still the old version at the next start.
    final check = await updater(installer: installer).confirmStart();

    expect(check, isA<StartFailed>());
    expect((check as StartFailed).pending.attempts, 1);
    expect(installer.confirmed, 0);
  });

  test(
    'install checks the signature again (a choice from elsewhere)',
    () async {
      final installer = _Installer();
      final app = updater(installer: installer);
      final update = (await app.check())!;
      final file = await app.download(update);
      final good = update.file;
      final tampered = UpdateChoice(
        update.release,
        UpdateFile(
          target: good.target,
          name: good.name,
          url: good.url,
          sha256: good.sha256,
          size: good.size + 1,
          signature: good.signature,
        ),
      );

      await expectLater(
        app.install(tampered, file),
        _stage(UpdateStage.signature),
      );
      expect(installer.installs, isEmpty);
      expect(store.pending, isNull);
    },
  );

  test('a refused install restores the note from before', () async {
    final earlier = PendingInstall(
      version: '1.2.5',
      target: 'windows-x64',
      attempts: 1,
      at: DateTime.utc(2026, 11, 1),
    );
    store.pending = earlier;
    final app = updater(installer: _Installer(fails: true));
    final update = (await app.check())!;
    final file = await app.download(update);

    await expectLater(app.install(update, file), _stage(UpdateStage.install));
    expect(store.pending, earlier);
  });

  test('an error after the installer started keeps the note', () async {
    final app = updater(installer: _Installer(crashes: true));
    final update = (await app.check())!;
    final file = await app.download(update);

    await expectLater(app.install(update, file), throwsStateError);
    expect(store.pending!.version, '1.3.0');
  });

  test('openManually needs a file or a release page', () async {
    final app = updater();
    final noPage = UpdateChoice(
      UpdateRelease(version: '1.3.0', files: release.files),
      release.files['windows-x64']!,
    );

    await expectLater(app.openManually(noPage), _stage(UpdateStage.install));
  });

  test('cancel stops the download', () async {
    final downloader = _Downloader();

    await updater(downloader: downloader).cancel();

    expect(downloader.cancelled, isTrue);
  });

  test('a landed update removes its own download only', () async {
    final installer = _Installer();
    final app = updater(installer: installer);
    final update = (await app.check())!;
    final file = await app.download(update);
    // Something else of the app's in the same folder.
    final mine = File('${file.parent.path}/settings.json')
      ..writeAsStringSync('{}');
    final part = File('${file.path}.part')..writeAsStringSync('x');
    await app.install(update, file);
    expect(store.pending!.fileName, p.basename(file.path));

    await updater(current: '1.3.0', installer: installer).confirmStart();

    expect(file.existsSync(), isFalse);
    expect(part.existsSync(), isFalse);
    expect(mine.existsSync(), isTrue);
  });

  test(
    'a download still held at the first start goes at a later one',
    () async {
      final installer = _Installer();
      final app = updater(installer: installer);
      final update = (await app.check())!;
      final file = await app.download(update);
      await app.install(update, file);
      // The installer still has its file open as the new version starts.
      final held = file.openSync();

      await updater(current: '1.3.0', installer: installer).confirmStart();
      expect(file.existsSync(), isTrue);
      final note = File('${file.parent.path}/leftover-downloads.json');
      expect(note.existsSync(), isTrue);

      held.closeSync();
      await updater(current: '1.3.0', installer: installer).confirmStart();

      expect(file.existsSync(), isFalse);
      expect(note.existsSync(), isFalse);
    },
    // Only Windows refuses to delete a file that is open.
    skip: !Platform.isWindows,
  );

  test(
    'a newer download that reused the held one\'s name is left alone',
    () async {
      final installer = _Installer();
      final app = updater(installer: installer);
      final update = (await app.check())!;
      final file = await app.download(update);
      await app.install(update, file);
      final held = file.openSync();
      await updater(current: '1.3.0', installer: installer).confirmStart();
      held.closeSync();
      final note = File('${file.parent.path}/leftover-downloads.json');
      expect(note.existsSync(), isTrue);

      // A newer version downloads to the same name, not installed yet, and
      // its next download still underway.
      file.writeAsBytesSync([..._installer, 1, 2, 3]);
      final part = File('${file.path}.part')..writeAsStringSync('x');
      await updater(current: '1.3.0', installer: installer).confirmStart();

      expect(file.lengthSync(), _installer.length + 3);
      expect(part.existsSync(), isTrue);
      expect(note.existsSync(), isFalse);
    },
    skip: !Platform.isWindows,
  );

  test('a noted file a pending install still needs stays', () async {
    final app = updater();
    final update = (await app.check())!;
    final file = await app.download(update);
    await app.install(update, file);
    final stat = file.statSync();
    final note = File('${file.parent.path}/leftover-downloads.json')
      ..writeAsStringSync(
        jsonEncode([
          {
            'name': p.basename(file.path),
            'size': stat.size,
            'modified': stat.modified.millisecondsSinceEpoch,
          },
        ]),
      );

    // The install didn't land: the app still runs 1.2.0.
    final check = await updater().confirmStart();

    expect(check, isA<StartFailed>());
    expect(file.existsSync(), isTrue);
    expect(note.existsSync(), isFalse);
  });

  test('the person cancelling the system\'s box forgets the note', () async {
    final installer = _Installer();
    final app = updater(installer: installer);
    final update = (await app.check())!;
    final file = await app.download(update);
    await app.install(update, file);
    expect(store.pending, isNotNull);

    installer.outcomes.add(
      const InstallResult(InstallOutcome.waitingForPerson),
    );
    await pumpEventQueue();
    expect(store.pending, isNotNull);
    installer.outcomes.add(const InstallResult(InstallOutcome.cancelled));
    await pumpEventQueue();

    expect(store.pending, isNull);
  });

  test('a failed install stays noted for the next start', () async {
    final installer = _Installer();
    final app = updater(installer: installer);
    final update = (await app.check())!;
    final file = await app.download(update);
    await app.install(update, file);

    installer.outcomes.add(
      const InstallResult(InstallOutcome.failed, reason: 'incompatible'),
    );
    await pumpEventQueue();

    expect(store.pending?.version, '1.3.0');
  });

  test('a release signed by another key is never offered', () async {
    final other = await SigningKey.generate();
    final lines = <String>[];

    final choice = await updater(
      keys: [await other.publicKey()],
      log: lines.add,
    ).check();

    expect(choice, isNull);
    expect(lines.join(' '), contains('not signed by a trusted key'));
  });

  group('unverifiedVersion', () {
    // A release of [version] signed by [by].
    Future<UpdateRelease> signedBy(SigningKey by, String version) async {
      final file = File('${dir.path}/App-Setup-$version.exe')
        ..writeAsBytesSync(_installer);
      final entry = await signFile(
        key: by,
        message: appReleaseMessage('my_app'),
        target: 'windows-x64',
        version: version,
        file: file,
      );
      return ReleaseManifest(files: {'windows-x64': entry}).toRelease(
        version: version,
        assets: {entry.name: Uri.parse('https://github.com/me/app/x.exe')},
      );
    }

    test('null when the update offered is signed', () async {
      final app = updater();

      expect(await app.check(), isNotNull);
      expect(app.unverifiedVersion, isNull);
    });

    test('null when up to date', () async {
      final app = updater(current: '1.3.0');

      expect(await app.check(), isNull);
      expect(app.unverifiedVersion, isNull);
    });

    test("the newest version when none is signed by the app's keys: "
        "a newer version is out, not 'up to date'", () async {
      final other = await SigningKey.generate();
      final app = updater(
        keys: [await other.publicKey()],
        releases: [await signedBy(key, '1.4.0'), release],
      );

      expect(await app.check(), isNull);
      expect(app.unverifiedVersion, '1.4.0');
    });

    test('set beside an older signed release that is offered', () async {
      final other = await SigningKey.generate();
      final app = updater(releases: [await signedBy(other, '1.4.0'), release]);

      final choice = await app.check();

      expect(choice!.release.version, '1.3.0');
      expect(app.unverifiedVersion, '1.4.0');
    });

    test('a skipped version is never reported', () async {
      final other = await SigningKey.generate();
      final app = updater(keys: [await other.publicKey()]);

      expect(await app.check(skipped: '1.3.0'), isNull);
      expect(app.unverifiedVersion, isNull);
    });

    test("a version the app's own rule leaves out is never reported", () async {
      final other = await SigningKey.generate();
      final app = updater(keys: [await other.publicKey()]);

      expect(await app.check(eligible: (_) => false), isNull);
      expect(app.unverifiedVersion, isNull);
    });

    test("set when the app's own verifier throws", () async {
      final app = AppSelfUpdate(
        source: _Feed([release]),
        appId: 'my_app',
        publicKeys: [publicKey],
        verifier: const _Throwing(),
        currentVersion: '1.2.0',
        quit: () async {},
        targets: const ['windows-x64'],
        installer: _Installer(),
        downloader: _Downloader(),
        folder: Directory('${dir.path}/updates'),
        recovery: store,
      );

      expect(await app.check(), isNull);
      expect(app.unverifiedVersion, '1.3.0');
    });

    test('the newest, whatever order the source lists them in', () async {
      final other = await SigningKey.generate();
      final app = updater(releases: [release, await signedBy(other, '1.4.0')]);

      final choice = await app.check();

      expect(choice!.release.version, '1.3.0');
      expect(app.unverifiedVersion, '1.4.0');
    });

    test(
      'an older check finishing after a newer one leaves its answer',
      () async {
        final other = await SigningKey.generate();
        final feed = _HeldFeed([release]);
        final app = AppSelfUpdate(
          source: feed,
          appId: 'my_app',
          publicKeys: [await other.publicKey()],
          currentVersion: '1.2.0',
          quit: () async {},
          targets: const ['windows-x64'],
          installer: _Installer(),
          downloader: _Downloader(),
          folder: Directory('${dir.path}/updates'),
          recovery: store,
        );

        // A background check that skips 1.3.0, then "Check now" that doesn't.
        final background = app.check(skipped: '1.3.0');
        final now = app.check();
        feed.release(1);
        await now;
        expect(app.unverifiedVersion, '1.3.0');

        feed.release(0);
        await background;
        expect(app.unverifiedVersion, '1.3.0');
      },
    );

    test('each check starts afresh, a failed one included', () async {
      final other = await SigningKey.generate();
      final feed = _Feed([release]);
      final app = AppSelfUpdate(
        source: feed,
        appId: 'my_app',
        publicKeys: [await other.publicKey()],
        currentVersion: '1.2.0',
        quit: () async {},
        targets: const ['windows-x64'],
        installer: _Installer(),
        downloader: _Downloader(),
        folder: Directory('${dir.path}/updates'),
        recovery: store,
      );
      await app.check();
      expect(app.unverifiedVersion, '1.3.0');

      feed.offline = true;
      await expectLater(app.check(), _stage(UpdateStage.check));
      expect(app.unverifiedVersion, isNull);

      feed.offline = false;
      await app.check();
      expect(app.unverifiedVersion, '1.3.0');
    });
  });

  group('releasesPage', () {
    test("GitHub's releases list, from the app's own owner and repo", () {
      final app = AppSelfUpdate.github(
        owner: 'me',
        repo: 'my_app',
        appId: 'my_app',
        publicKeys: [publicKey],
        currentVersion: '1.2.0',
        quit: () async {},
        targets: const ['windows-x64'],
        installer: _Installer(),
        downloader: _Downloader(),
        folder: Directory('${dir.path}/updates'),
        recovery: store,
      );

      expect(
        app.releasesPage,
        Uri.parse('https://github.com/me/my_app/releases'),
      );
    });

    test('null for a source of its own', () {
      expect(updater().releasesPage, isNull);
    });
  });

  test("an app's verifier that throws passes the release over", () async {
    final lines = <String>[];

    final choice = await AppSelfUpdate(
      source: _Feed([release]),
      appId: 'my_app',
      publicKeys: [publicKey],
      verifier: const _Throwing(),
      currentVersion: '1.2.0',
      quit: () async {},
      targets: const ['windows-x64'],
      installer: _Installer(),
      downloader: _Downloader(),
      folder: Directory('${dir.path}/updates'),
      recovery: store,
      log: lines.add,
    ).check();

    expect(choice, isNull);
    expect(lines.join(' '), contains("signature couldn't be read"));
  });
}

/// Each list() waits until [release] lets that call (0 for the first) go.
class _HeldFeed implements ReleaseSource {
  _HeldFeed(this.releases);

  final List<UpdateRelease> releases;
  final _holds = <Completer<void>>[];

  Completer<void> _hold(int call) {
    while (_holds.length <= call) {
      _holds.add(Completer<void>());
    }
    return _holds[call];
  }

  void release(int call) => _hold(call).complete();

  var _calls = 0;

  @override
  Future<List<ReleaseListing>> list() async {
    await _hold(_calls++).future;
    return [
      for (final r in releases)
        ReleaseListing(version: r.version, load: () async => r),
    ];
  }
}

class _Throwing implements ReleaseVerifier {
  const _Throwing();

  @override
  Future<bool> verify(UpdateRelease release, UpdateFile file) =>
      throw const FormatException('bad signature');
}
