import 'dart:io';

import 'package:app_self_update/app_self_update.dart';
import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show AppLifecycleState;
import 'package:flutter_test/flutter_test.dart';

const _channel = MethodChannel('app_self_update/android');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  late Directory dir;
  late File apk;
  late UpdateFile entry;
  late List<MethodCall> calls;
  late Map<String, Object?> state;
  String? archive;
  var reopens = true;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('asu-android-');
    apk = File('${dir.path}/app.apk')..writeAsBytesSync(List.filled(64, 7));
    entry = UpdateFile(
      target: 'android-arm64-v8a',
      name: 'app.apk',
      url: Uri.parse('https://example.com/app.apk'),
      sha256: crypto.sha256.convert(apk.readAsBytesSync()).toString(),
      size: 64,
    );
    calls = [];
    state = {
      'sdk': 34,
      'requestDeclared': true,
      'noActionDeclared': true,
      'canRequest': true,
      'installer': 'com.example.app',
    };
    archive = '1.3.0';
    reopens = true;
    messenger.setMockMethodCallHandler(_channel, (call) async {
      calls.add(call);
      return switch (call.method) {
        'readiness' => state,
        'archivePackage' => archive,
        'install' => true,
        'reopenPending' => reopens,
        'notifyReady' => true,
        'openSettings' => true,
        _ => null,
      };
    });
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(_channel, null);
    dir.deleteSync(recursive: true);
  });

  // Android telling Dart how a session ended.
  Future<void> nativeSays(String status, [String? detail]) async {
    await messenger.handlePlatformMessage(
      _channel.name,
      _channel.codec.encodeMethodCall(
        MethodCall('result', {'status': status, 'detail': detail}),
      ),
      (_) {},
    );
    await pumpEventQueue();
  }

  group('readiness', () {
    test('ready with the permissions and the setting on', () async {
      expect(await AndroidApkInstaller().readiness(), isA<InstallReady>());
    });

    test('an install from Google Play never updates itself', () async {
      state['installer'] = AndroidApkInstaller.playStore;
      expect(
        await AndroidApkInstaller().readiness(),
        isA<InstallUnsupported>().having(
          (r) => r.reason,
          'reason',
          contains('Google Play'),
        ),
      );
    });

    test('a manifest without the permission is unsupported', () async {
      state['requestDeclared'] = false;
      expect(
        await AndroidApkInstaller().readiness(),
        isA<InstallUnsupported>().having(
          (r) => r.reason,
          'reason',
          contains('REQUEST_INSTALL_PACKAGES'),
        ),
      );
    });

    test('"Install unknown apps" off needs the permission', () async {
      state['canRequest'] = false;
      expect(
        await AndroidApkInstaller().readiness(),
        isA<InstallNeedsPermission>(),
      );
    });

    test('no plugin (a test, a build without it) is unsupported', () async {
      messenger.setMockMethodCallHandler(_channel, null);
      expect(
        await AndroidApkInstaller().readiness(),
        isA<InstallUnsupported>(),
      );
    });
  });

  group('install', () {
    test('asked by the person: Android\'s box, notices passed', () async {
      final installer = AndroidApkInstaller(
        notices: () => const AndroidUpdateNotices(
          channelName: 'Updates',
          readyTitle: 'Update ready',
          readyText: 'Tap to install',
          updatedTitle: 'Updated',
        ),
      );

      final start = await installer.install(apk, entry);

      expect(start, InstallStart.waitingForPerson);
      final install = calls.singleWhere((c) => c.method == 'install');
      expect(install.arguments['silent'], isFalse);
      expect(install.arguments['path'], apk.path);
      expect(install.arguments['notices']['readyTitle'], 'Update ready');
      expect(install.arguments['notices']['channelId'], 'app_self_update');
    });

    test('unattended: no tap asked for, and no notices given', () async {
      final start = await AndroidApkInstaller().install(
        apk,
        entry,
        mode: InstallMode.onQuit,
      );

      expect(start, InstallStart.started);
      final install = calls.singleWhere((c) => c.method == 'install');
      expect(install.arguments['silent'], isTrue);
      expect(install.arguments['notices'], isNull);
    });

    test('a file changed since its check never reaches Android', () async {
      apk.writeAsBytesSync(List.filled(64, 8));

      await expectLater(
        AndroidApkInstaller().install(apk, entry),
        throwsA(
          isA<UpdateFailure>().having(
            (e) => e.stage,
            'stage',
            UpdateStage.install,
          ),
        ),
      );
      expect(calls.where((c) => c.method == 'install'), isEmpty);
    });

    test('another app\'s APK is refused', () async {
      archive = null;

      await expectLater(
        AndroidApkInstaller().install(apk, entry),
        throwsA(
          isA<UpdateFailure>().having(
            (e) => e.reason,
            'reason',
            'not an APK of this app',
          ),
        ),
      );
      expect(calls.where((c) => c.method == 'install'), isEmpty);
    });

    test('without the setting it fails at permission', () async {
      state['canRequest'] = false;

      await expectLater(
        AndroidApkInstaller().install(apk, entry),
        throwsA(
          isA<UpdateFailure>().having(
            (e) => e.stage,
            'stage',
            UpdateStage.permission,
          ),
        ),
      );
    });

    test('a session Android refuses to start is an install failure', () async {
      messenger.setMockMethodCallHandler(_channel, (call) async {
        if (call.method == 'install') {
          throw PlatformException(code: 'install', message: 'no space');
        }
        return switch (call.method) {
          'readiness' => state,
          'archivePackage' => archive,
          _ => null,
        };
      });

      await expectLater(
        AndroidApkInstaller().install(apk, entry),
        throwsA(
          isA<UpdateFailure>().having((e) => e.reason, 'reason', 'no space'),
        ),
      );
    });
  });

  group('results', () {
    test('each session end reaches the app', () async {
      final installer = AndroidApkInstaller();
      final results = <InstallResult>[];
      installer.results.listen(results.add);

      await nativeSays('installed');
      await nativeSays('cancelled', '3');
      await nativeSays('failed', '4 INSTALL_FAILED_UPDATE_INCOMPATIBLE');

      expect(results.map((r) => r.outcome), [
        InstallOutcome.installed,
        InstallOutcome.cancelled,
        InstallOutcome.failed,
      ]);
      expect(results.last.reason, contains('INCOMPATIBLE'));
    });

    test('asked by the person, Android\'s box opens by itself', () async {
      final installer = AndroidApkInstaller();
      final results = <InstallResult>[];
      installer.results.listen(results.add);
      await installer.install(apk, entry);

      await nativeSays('waitingForPerson');

      expect(calls.map((c) => c.method), contains('reopenPending'));
      expect(calls.map((c) => c.method), isNot(contains('notifyReady')));
      expect(results.single.outcome, InstallOutcome.waitingForPerson);
    });

    test('from the background the notice offers the box instead', () async {
      reopens = false;
      final installer = AndroidApkInstaller();
      await installer.install(apk, entry);

      await nativeSays('waitingForPerson');

      final notify = calls.singleWhere((c) => c.method == 'notifyReady');
      expect(notify.arguments['waiting'], isTrue);
    });

    test('in the background the box isn\'t tried: the notice shows', () async {
      final binding = TestWidgetsFlutterBinding.instance;
      binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      addTearDown(
        () => binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed),
      );
      final installer = AndroidApkInstaller();
      await installer.install(apk, entry);

      await nativeSays('waitingForPerson');

      expect(calls.map((c) => c.method), isNot(contains('reopenPending')));
      expect(calls.map((c) => c.method), contains('notifyReady'));
    });

    test('the plugin hears that this engine listens, once', () async {
      final installer = AndroidApkInstaller();
      await installer.readiness();
      await installer.readiness();

      expect(calls.where((c) => c.method == 'listen'), hasLength(1));
    });

    test('a newer installer takes the results; the older one\'s dispose '
        'leaves it', () async {
      final older = AndroidApkInstaller();
      await older.readiness();
      final newer = AndroidApkInstaller();
      final got = <InstallOutcome>[];
      newer.results.listen((r) => got.add(r.outcome));
      await pumpEventQueue();

      older.dispose();
      await nativeSays('installed');

      expect(got, [InstallOutcome.installed]);
      expect(calls.map((c) => c.method), isNot(contains('unlisten')));
    });

    test(
      'the last installer disposed tells the plugin it stops listening',
      () async {
        final installer = AndroidApkInstaller();
        await installer.readiness();

        installer.dispose();
        await pumpEventQueue();

        expect(calls.map((c) => c.method), contains('unlisten'));
      },
    );

    test('unattended, the box is left to the app and the notice', () async {
      final installer = AndroidApkInstaller();
      await installer.install(apk, entry, mode: InstallMode.onQuit);

      await nativeSays('waitingForPerson');

      expect(calls.map((c) => c.method), isNot(contains('reopenPending')));
    });

    test('an app running its own flow opens the box itself', () async {
      final installer = AndroidApkInstaller(opensBox: false);
      await installer.install(apk, entry);

      await nativeSays('waitingForPerson');

      expect(calls.map((c) => c.method), isNot(contains('reopenPending')));
      expect(calls.map((c) => c.method), isNot(contains('notifyReady')));
    });
  });

  test('apkVersion reads the version, null for another app', () async {
    expect(await AndroidApkInstaller().apkVersion(apk), '1.3.0');
    archive = null;
    expect(await AndroidApkInstaller().apkVersion(apk), isNull);
  });
}
