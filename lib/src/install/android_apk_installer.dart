/// Android: the app installs its own APK through a `PackageInstaller`
/// session (the plugin's Kotlin side).
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

import '../failure.dart';
import '../file_check.dart';
import '../model.dart';
import 'update_installer.dart';

/// The two notices' words, in the app's language at install time: Android
/// shows them while no Dart runs. Without them the package posts nothing.
class AndroidUpdateNotices {
  /// Notices on the notification channel [channelId] (named [channelName]).
  const AndroidUpdateNotices({
    required this.channelName,
    required this.readyTitle,
    required this.readyText,
    required this.updatedTitle,
    this.readyOpenText = '',
    this.channelId = 'app_self_update',
    this.smallIcon,
  });

  /// The notification channel's id; an app's existing channel works too.
  final String channelId;

  /// The channel's name, shown in the system's settings.
  final String channelName;

  /// "Ready" when Android wants its box tapped and the app isn't there to
  /// open it: the tap opens the box.
  final String readyTitle;

  /// The text under [readyTitle].
  final String readyText;

  /// The text under [readyTitle] from [AndroidApkInstaller.notifyReady]
  /// when no install waits yet: the tap opens the app.
  final String readyOpenText;

  /// "Updated", once the new version is in place after the app's own
  /// install: the tap opens it (Android doesn't reopen an app it replaced).
  final String updatedTitle;

  /// The app's drawable for the status bar (its resource name, such as
  /// `ic_stat_update`); Android's download icon otherwise.
  final String? smallIcon;

  Map<String, String> _toMap() => {
    'channelId': channelId,
    'channelName': channelName,
    'readyTitle': readyTitle,
    'readyText': readyText,
    'readyOpenText': readyOpenText,
    'updatedTitle': updatedTitle,
    'smallIcon': ?smallIcon,
  };
}

/// Android: installs the app's own APK, with no tap on Android 12+ where
/// Android allows it.
///
/// The app declares two permissions itself (the package doesn't, so a
/// Google Play build never carries them): `REQUEST_INSTALL_PACKAGES` and
/// `UPDATE_PACKAGES_WITHOUT_USER_ACTION`. The README has the lines.
///
/// - [InstallMode.now] (the person asked): Android's own box, which offers
///   to open the new version once installed. Returns
///   [InstallStart.waitingForPerson]; the box opens by itself.
/// - [InstallMode.onQuit] (unattended, say while the app is in the
///   background): no tap on Android 12+ when the new APK targets a recent
///   enough SDK. Returns [InstallStart.started]. Android may still ask
///   (older Android, some phones): then [results] says
///   [InstallOutcome.waitingForPerson] and the "ready" notice shows when the
///   app isn't in front.
///
/// Android ends the app while it replaces it and doesn't reopen it: the
/// "updated" notice ([AndroidUpdateNotices]) lets the person open it.
class AndroidApkInstaller implements UpdateInstaller {
  /// An installer with the app's [notices] (read at each install, so they
  /// follow the app's language), or none. With [opensBox] false, an app
  /// that runs its own flow opens Android's box itself ([reopenPending]).
  AndroidApkInstaller({
    AndroidUpdateNotices? Function()? notices,
    this.opensBox = true,
    MethodChannel? channel,
  }) : _notices = notices,
       _channel = channel ?? const MethodChannel('app_self_update/android');

  /// Whether Android's box opens by itself after an install the person
  /// asked for ([InstallMode.now]).
  final bool opensBox;

  final AndroidUpdateNotices? Function()? _notices;
  final MethodChannel _channel;
  final _results = StreamController<InstallResult>.broadcast();

  // The install the person asked for opens Android's box as soon as it is
  // there.
  var _attended = false;

  // The instance whose handler holds each channel: the newest one used.
  static final _listening = <String, AndroidApkInstaller>{};

  // Takes the channel's results for this instance, the first time it is
  // used (not when built: an app may build one before Flutter is ready),
  // and tells the plugin this engine listens.
  Future<void> _listen() async {
    if (identical(_listening[_channel.name], this)) return;
    _listening[_channel.name] = this;
    _channel.setMethodCallHandler(_onCall);
    try {
      await _channel.invokeMethod<bool>('listen');
    } on MissingPluginException {
      // No plugin (a test, a build without it): readiness says so.
    }
  }

  /// The Google Play Store's package: its installs never update themselves.
  static const playStore = 'com.android.vending';

  @override
  Future<InstallReadiness> readiness() async {
    await _listen();
    final Map<Object?, Object?> state;
    try {
      state =
          await _channel.invokeMapMethod<Object?, Object?>('readiness') ??
          const {};
    } on MissingPluginException {
      return const InstallUnsupported('the plugin is not registered');
    }
    if (state['installer'] == playStore) {
      return const InstallUnsupported('installed from Google Play');
    }
    if (state['requestDeclared'] != true) {
      return const InstallUnsupported(
        'REQUEST_INSTALL_PACKAGES is not in the app\'s manifest',
      );
    }
    if (state['canRequest'] != true) return const InstallNeedsPermission();
    return const InstallReady();
  }

  @override
  Future<bool> openSettings() async =>
      await _channel.invokeMethod<bool>('openSettings') ?? false;

  @override
  Future<InstallStart> install(
    File file,
    UpdateFile entry, {
    InstallMode mode = InstallMode.now,
  }) async {
    switch (await readiness()) {
      case InstallUnsupported(:final reason):
        throw UpdateFailure(UpdateStage.unsupported, reason);
      case InstallNeedsPermission():
        throw const UpdateFailure(
          UpdateStage.permission,
          'installing needs a permission',
        );
      case InstallReady():
        break;
    }
    if (!await fileMatches(file, sha256: entry.sha256, size: entry.size)) {
      throw const UpdateFailure(
        UpdateStage.install,
        'changed since it was checked',
      );
    }
    // Android checks the signing key itself; this catches another app's
    // APK signed into this app's release by mistake.
    final String? version;
    try {
      version = await apkVersion(file);
    } on PlatformException catch (e) {
      throw UpdateFailure(UpdateStage.install, 'unreadable APK: ${e.message}');
    }
    if (version == null) {
      throw const UpdateFailure(UpdateStage.install, 'not an APK of this app');
    }
    _attended = mode == InstallMode.now;
    try {
      await _channel.invokeMethod<bool>('install', {
        'path': file.path,
        'silent': mode == InstallMode.onQuit,
        'notices': _notices?.call()?._toMap(),
      });
    } on PlatformException catch (e) {
      throw UpdateFailure(UpdateStage.install, '${e.message}');
    }
    return mode == InstallMode.now
        ? InstallStart.waitingForPerson
        : InstallStart.started;
  }

  /// The version name of the APK at [file] when it is one of this app, else
  /// null. Throws `PlatformException` when it can't be read (slow or
  /// failing storage: worth a retry).
  Future<String?> apkVersion(File file) =>
      _channel.invokeMethod<String>('archivePackage', {'path': file.path});

  @override
  Future<bool> reopenPending() async {
    await _listen();
    return await _channel.invokeMethod<bool>('reopenPending') ?? false;
  }

  /// The "ready" notice now ([AndroidUpdateNotices.readyTitle]): its tap
  /// opens Android's box when [waiting] and one is there, else the app (its
  /// [AndroidUpdateNotices.readyOpenText]). For an app that tells the person
  /// while it's in the background. False when nothing was posted.
  Future<bool> notifyReady({required bool waiting}) async =>
      await _channel.invokeMethod<bool>('notifyReady', {
        'waiting': waiting,
        'notices': _notices?.call()?._toMap(),
      }) ??
      false;

  @override
  Stream<InstallResult> get results {
    unawaited(_listen());
    return _results.stream;
  }

  @override
  Future<void> confirmStarted() async {}

  Future<void> _onCall(MethodCall call) async {
    if (call.method != 'result') return;
    final args = call.arguments;
    final status = args is Map ? args['status'] : null;
    final detail = args is Map ? args['detail'] as String? : null;
    final outcome = switch (status) {
      'installed' => InstallOutcome.installed,
      'waitingForPerson' => InstallOutcome.waitingForPerson,
      'cancelled' => InstallOutcome.cancelled,
      _ => InstallOutcome.failed,
    };
    if (outcome == InstallOutcome.waitingForPerson && _attended && opensBox) {
      // The person asked a moment ago: the box opens now if the app is in
      // front. From the background Android refuses without a word, so the
      // notice offers it instead.
      final state = SchedulerBinding.instance.lifecycleState;
      final inFront = state == null || state == AppLifecycleState.resumed;
      if (!inFront || !await reopenPending()) {
        await notifyReady(waiting: true);
      }
    }
    if (outcome != InstallOutcome.waitingForPerson) _attended = false;
    if (!_results.isClosed) {
      _results.add(InstallResult(outcome, reason: detail));
    }
  }

  /// Stops listening (tests, or an app replacing its installer); a newer
  /// installer's listening stays. With none left, the plugin shows its
  /// notices again instead of reporting to nobody.
  void dispose() {
    if (identical(_listening[_channel.name], this)) {
      _listening.remove(_channel.name);
      _channel.setMethodCallHandler(null);
      unawaited(_unlisten());
    }
    _results.close();
  }

  Future<void> _unlisten() async {
    try {
      await _channel.invokeMethod<bool>('unlisten');
    } on MissingPluginException {
      // No plugin: nothing listens there.
    } on PlatformException {
      // An older plugin without it: the engine stays listed until it ends.
    }
  }
}
