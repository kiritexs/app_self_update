import 'dart:async';
import 'dart:io';

import 'package:app_self_update/app_self_update.dart';
import 'package:app_self_update_example/self_update_card.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:remote_update_gate/remote_update_gate.dart';

final _bytes = List.generate(4000, (i) => (i * 7) % 256);

class _Feed implements ReleaseSource {
  _Feed(this.releases);

  final List<UpdateRelease> releases;

  @override
  Future<List<ReleaseListing>> list() async => [
    for (final release in releases)
      ReleaseListing(version: release.version, load: () async => release),
  ];
}

/// Writes the installer, answers [end], or waits for [hold].
class _Downloader implements ReleaseDownloader {
  _Downloader({this.end = DownloadEnd.completed, this.hold});

  final DownloadEnd end;
  final Completer<void>? hold;
  var calls = 0;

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
    onProgress?.call(_bytes.length ~/ 2, _bytes.length);
    await hold?.future;
    if (end == DownloadEnd.completed) File(path).writeAsBytesSync(_bytes);
    return DownloadAttempt(end);
  }

  @override
  Future<void> cancelAll() async {}
}

class _Installer implements UpdateInstaller {
  _Installer({this.ready = const InstallReady()});

  final InstallReadiness ready;
  final installs = <InstallMode>[];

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
    installs.add(mode);
    return InstallStart.quitting;
  }

  @override
  Future<bool> reopenPending() async => false;

  @override
  Stream<InstallResult> get results => const Stream.empty();

  @override
  Future<void> confirmStarted() async {}
}

class _Store implements UpdateRecoveryStore {
  PendingInstall? pending;

  @override
  Future<PendingInstall?> load() async => pending;

  @override
  Future<void> save(PendingInstall value) async => pending = value;

  @override
  Future<void> clear() async => pending = null;
}

void main() {
  late Directory dir;
  late SigningKey key;
  late String publicKey;
  late UpdateRelease signed;

  setUpAll(() async {
    key = await SigningKey.generate();
    publicKey = await key.publicKey();
  });

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('card-');
    final file = File('${dir.path}/App-Setup-1.3.0.exe')
      ..writeAsBytesSync(_bytes);
    final entry = await signFile(
      key: key,
      message: appReleaseMessage('my_app'),
      target: 'windows-x64',
      version: '1.3.0',
      file: file,
    );
    signed = ReleaseManifest(files: {'windows-x64': entry}).toRelease(
      version: '1.3.0',
      assets: {entry.name: Uri.parse('https://github.com/me/app/a.exe')},
    );
  });
  tearDown(() => dir.delete(recursive: true));

  AppSelfUpdate updater({_Installer? installer, _Downloader? downloader}) =>
      AppSelfUpdate(
        source: _Feed([signed]),
        appId: 'my_app',
        publicKeys: [publicKey],
        currentVersion: '1.2.0',
        quit: () async {},
        targets: const ['windows-x64'],
        installer: installer ?? _Installer(),
        downloader: downloader ?? _Downloader(),
        folder: Directory('${dir.path}/updates'),
        recovery: _Store(),
      );

  UpdateCardData data({
    UpdateStatus status = UpdateStatus.optional,
    String latest = '1.3.0',
    VoidCallback? onUpdate,
    VoidCallback? onSkip,
    VoidCallback? onContinueOffline,
  }) => UpdateCardData(
    status: status,
    manifest: UpdateManifest(
      skippableVersion: latest,
      unskippableVersion: status == UpdateStatus.forced ? latest : '',
      message: 'New reciters.',
      latestVersion: latest,
    ),
    onUpdate: onUpdate ?? () {},
    onSkip: onSkip,
    onContinueOffline: onContinueOffline,
    downloadHost: 'github.com',
  );

  Future<void> show(WidgetTester t, UpdateCardData d, AppSelfUpdate u) =>
      t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SelfUpdateCard(data: d, updater: u),
          ),
        ),
      );

  // The update flow does real file and crypto work: let it run outside the
  // fake clock until [done] holds.
  Future<void> settle(WidgetTester t, bool Function() done) async {
    for (var i = 0; i < 100 && !done(); i++) {
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await t.pump();
    }
    expect(done(), isTrue, reason: 'the flow did not finish');
  }

  testWidgets('an optional update: text, Skip, and Update now installs', (
    t,
  ) async {
    var skipped = 0;
    final installer = _Installer();
    await show(t, data(onSkip: () => skipped++), updater(installer: installer));

    expect(find.text('Update available'), findsOneWidget);
    expect(find.text('Version 1.3.0'), findsOneWidget);
    expect(find.text('New reciters.'), findsOneWidget);

    await t.tap(find.text('Skip this version'));
    expect(skipped, 1);

    await t.tap(find.text('Update now'));
    await settle(t, () => installer.installs.isNotEmpty);
    await settle(
      t,
      () => find.text('Closing to install.').evaluate().isNotEmpty,
    );

    expect(installer.installs.single, InstallMode.now);
    // News, not a problem: no browser fallback offered.
    expect(find.textContaining('in the browser'), findsNothing);
  });

  testWidgets('a forced update has no Skip; Continue offline when given', (
    t,
  ) async {
    var offline = 0;
    await show(
      t,
      data(
        status: UpdateStatus.forced,
        onSkip: null,
        onContinueOffline: () => offline++,
      ),
      updater(),
    );

    expect(find.text('Update required'), findsOneWidget);
    expect(find.text('Skip this version'), findsNothing);
    await t.tap(find.text('Continue offline'));
    expect(offline, 1);
  });

  testWidgets('while it works the button is off and shows progress', (t) async {
    final hold = Completer<void>();
    final downloader = _Downloader(hold: hold);
    await show(t, data(), updater(downloader: downloader));

    await t.tap(find.text('Update now'));
    await settle(t, () => downloader.calls == 1);

    expect(find.text('Updating…'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    expect(find.text('Skip this version'), findsNothing);
    final button = t.widget<FilledButton>(find.byType(FilledButton));
    expect(button.onPressed, isNull);
    await t.tap(find.text('Updating…'), warnIfMissed: false);
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    expect(downloader.calls, 1, reason: 'a second tap starts nothing');

    hold.complete();
    await settle(
      t,
      () => find.text('Closing to install.').evaluate().isNotEmpty,
    );
  });

  testWidgets('a copy that cannot update itself offers the browser', (t) async {
    var opened = 0;
    final installer = _Installer(
      ready: const InstallUnsupported('per machine'),
    );
    await show(
      t,
      data(onUpdate: () => opened++),
      updater(installer: installer),
    );

    await t.tap(find.text('Update now'));
    await settle(
      t,
      () => find.textContaining('can\'t update itself').evaluate().isNotEmpty,
    );

    expect(installer.installs, isEmpty);
    await t.tap(find.text('Open the download in the browser (github.com)'));
    expect(opened, 1);
    expect(find.text('Update now'), findsOneWidget, reason: 'can try again');
  });

  testWidgets('a newer release without a signed file is not swapped for an '
      'older one', (t) async {
    final installer = _Installer();
    await show(t, data(latest: '1.4.0'), updater(installer: installer));

    await t.tap(find.text('Update now'));
    await settle(
      t,
      () => find
          .textContaining('Version 1.4.0 has no signed file')
          .evaluate()
          .isNotEmpty,
    );

    expect(installer.installs, isEmpty);
  });

  testWidgets('a file that fails its hash check is reported, not installed', (
    t,
  ) async {
    final installer = _Installer();
    await show(
      t,
      data(),
      updater(
        installer: installer,
        downloader: _Downloader(end: DownloadEnd.hashMismatch),
      ),
    );

    await t.tap(find.text('Update now'));
    await settle(
      t,
      () => find.textContaining('Stopped at sha256').evaluate().isNotEmpty,
    );

    expect(installer.installs, isEmpty);
  });

  testWidgets('at 200% text and a narrow window nothing overflows', (t) async {
    t.view.physicalSize = const Size(360, 800);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(
            size: Size(360, 800),
            textScaler: TextScaler.linear(2),
          ),
          child: Scaffold(
            body: SingleChildScrollView(
              child: SelfUpdateCard(
                data: data(onSkip: () {}, onContinueOffline: () {}),
                updater: updater(),
              ),
            ),
          ),
        ),
      ),
    );

    expect(t.takeException(), isNull);
    expect(find.text('Update now'), findsOneWidget);
  });
}
