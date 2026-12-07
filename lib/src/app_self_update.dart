/// The facade: a safe self-update in a few lines.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:steadfast_downloader/steadfast_downloader.dart'
    show StreamingDownloader;

import 'failure.dart';
import 'github_release_source.dart';
import 'install/android_apk_installer.dart';
import 'install/install_kind.dart';
import 'install/installer_for_platform.dart';
import 'install/manual_installer.dart';
import 'install/update_installer.dart';
import 'model.dart';
import 'recovery.dart';
import 'release_downloader.dart';
import 'release_manifest.dart';
import 'release_source.dart';
import 'steadfast_release_downloader.dart';
import 'targets.dart';
import 'update_fetcher.dart';
import 'verifier.dart';
import 'version.dart';

/// Checks for, downloads and installs a signed update of the running app.
///
/// It shows nothing: the app keeps its own notice, buttons and timing, and
/// calls these steps:
///
/// ```dart
/// final updater = AppSelfUpdate.github(
///   owner: 'me', repo: 'my_app', appId: 'my_app',
///   publicKeys: [mainKey, backupKey],
///   currentVersion: packageInfo.version,
///   quit: myApp.quit,
/// );
/// await updater.confirmStart();               // once, early at start
/// final update = await updater.check();       // null: nothing to do
/// final file = await updater.download(update!);
/// await updater.install(update, file);
/// ```
///
/// Every step that fails throws [UpdateFailure] with its [UpdateStage].
class AppSelfUpdate {
  /// An updater reading [source].
  ///
  /// - [appId] and [publicKeys] (base64; a main key and a backup) build the
  ///   default [verifier]; the constructor throws when no key is valid, so a
  ///   misconfigured app trusts nothing.
  /// - [currentVersion] is the running version, a dotted version such as
  ///   `1.2.0` (with `package_info_plus`: `PackageInfo.version`, without the
  ///   build number). One that isn't a version means no update is offered.
  /// - [quit] ends the app through its own shutdown (never `exit()`).
  /// - [targets] default to [currentTargets]; [installer] to
  ///   [AndroidApkInstaller] on Android (pass your own to give it notices)
  ///   and [installerForPlatform] elsewhere (with [windowsSwitches] and
  ///   [windowsUnattendedSwitches] for the app's Inno Setup);
  ///   [folder] to `<application support>/updates` (a file downloaded
  ///   there goes once its update has started); [downloader] to
  ///   [SteadfastReleaseDownloader]; [recovery] to a [FileRecoveryStore] in
  ///   that folder.
  AppSelfUpdate({
    required this.source,
    required String appId,
    required List<String> publicKeys,
    required this.currentVersion,
    required Future<void> Function() quit,
    List<String>? targets,
    UpdateInstaller? installer,
    Directory? folder,
    ReleaseDownloader? downloader,
    ReleaseVerifier? verifier,
    UpdateRecoveryStore? recovery,
    ManualInstaller? manualInstaller,
    List<String> windowsSwitches = const [],
    List<String> windowsUnattendedSwitches = const [],
    void Function(String message)? log,
  }) : targets = targets ?? currentTargets(),
       verifier =
           verifier ?? Ed25519Verifier.forApp(appId, publicKeys: publicKeys),
       installer =
           installer ??
           (Platform.isAndroid
               ? AndroidApkInstaller()
               : installerForPlatform(
                   quit: quit,
                   windowsSwitches: windowsSwitches,
                   windowsUnattendedSwitches: windowsUnattendedSwitches,
                 )),
       downloader = downloader ?? SteadfastReleaseDownloader(),
       _folder = folder,
       _recovery = recovery,
       _manual =
           manualInstaller ??
           ManualInstaller(installKind: InstallKind.portable),
       _log = log ?? _noLog;

  /// An updater reading the releases of `github.com/<owner>/<repo>`; see
  /// [GitHubReleaseSource] and the main constructor. [clientFactory] (a
  /// proxy, your own certificates) serves both the release list and,
  /// without a [downloader] of your own, the download.
  factory AppSelfUpdate.github({
    required String owner,
    required String repo,
    required String appId,
    required List<String> publicKeys,
    required String currentVersion,
    required Future<void> Function() quit,
    int perPage = 30,
    GitHubReleaseCache? cache,
    String? tagPrefix,
    http.Client Function()? clientFactory,
    List<String>? targets,
    UpdateInstaller? installer,
    Directory? folder,
    ReleaseDownloader? downloader,
    ReleaseVerifier? verifier,
    UpdateRecoveryStore? recovery,
    ManualInstaller? manualInstaller,
    List<String> windowsSwitches = const [],
    List<String> windowsUnattendedSwitches = const [],
    void Function(String message)? log,
  }) => AppSelfUpdate(
    source: GitHubReleaseSource(
      owner: owner,
      repo: repo,
      perPage: perPage,
      cache: cache,
      userAgent: appId,
      tagPrefix: tagPrefix,
      clientFactory: clientFactory,
      log: log,
    ),
    appId: appId,
    publicKeys: publicKeys,
    currentVersion: currentVersion,
    quit: quit,
    targets: targets,
    installer: installer,
    folder: folder,
    downloader:
        downloader ??
        (clientFactory == null
            ? null
            : SteadfastReleaseDownloader(
                downloader: StreamingDownloader(clientFactory: clientFactory),
              )),
    verifier: verifier,
    recovery: recovery,
    manualInstaller: manualInstaller,
    windowsSwitches: windowsSwitches,
    windowsUnattendedSwitches: windowsUnattendedSwitches,
    log: log,
  );

  /// Where releases come from.
  final ReleaseSource source;

  /// The running version.
  final String currentVersion;

  /// The targets this app can run, best first.
  final List<String> targets;

  /// Decides whether a release file is trusted.
  final ReleaseVerifier verifier;

  /// Installs a fetched file.
  final UpdateInstaller installer;

  /// Downloads a release file.
  final ReleaseDownloader downloader;

  final Directory? _folder;
  final UpdateRecoveryStore? _recovery;
  final ManualInstaller _manual;
  final void Function(String message) _log;

  static void _noLog(String message) {}

  Directory? _resolvedFolder;
  Future<Directory> _updatesFolder() async => _resolvedFolder ??=
      _folder ??
      Directory(
        p.join((await getApplicationSupportDirectory()).path, 'updates'),
      );

  Future<UpdateRecoveryStore> _store() async =>
      _recovery ??
      FileRecoveryStore(
        File(p.join((await _updatesFolder()).path, _recoveryName)),
      );

  /// The newest release newer than [currentVersion] with a file for one of
  /// [targets], or null (up to date, no signed file for this system, or an
  /// unreadable [currentVersion]). [skipped] is the person's "skip this
  /// version"; [eligible] is the app's own rule (a staged rollout).
  ///
  /// Only a release whose entry is signed by one of the app's keys is
  /// offered: an unsigned or wrongly signed one is passed over (with a
  /// line in the log, and in [unverifiedVersion]), and an older signed
  /// release may be offered instead.
  ///
  /// Throws [UpdateFailure] at [UpdateStage.check] when the releases
  /// couldn't be read (offline, rate limited: [UpdateFailure.retryAt]), so
  /// "Check now" can say so instead of "up to date".
  Future<UpdateChoice?> check({
    String? skipped,
    bool includePrereleases = false,
    bool Function(UpdateRelease release)? eligible,
  }) async {
    // Only the check started last writes [unverifiedVersion]: an older one
    // finishing later (a background check beside "Check now") doesn't.
    final run = ++_checks;
    _unverified = null;
    if (!isValidVersion(currentVersion)) {
      _log('the running version "$currentVersion" is not a version');
      return null;
    }
    String? passedOver;
    final choice = await findUpdate(
      source,
      targets: targets,
      current: currentVersion,
      skipped: skipped,
      includePrereleases: includePrereleases,
      eligible: eligible,
      // Checked before it is offered, not only at download: a release
      // whose entry isn't signed by one of the app's keys could never be
      // installed, so offering it daily only wastes the person's taps.
      accept: (choice) async {
        final version = choice.release.version;
        try {
          if (await verifier.verify(choice.release, choice.file)) return true;
          _log('$version is not signed by a trusted key: passed over');
        } catch (e) {
          // An app's own verifier that throws: as untrusted, not a crash.
          _log("$version's signature couldn't be read: $e");
        }
        // Newest first, so the first one passed over is the newest.
        passedOver ??= version;
        return false;
      },
    );
    if (run == _checks) _unverified = passedOver;
    _log(
      choice == null
          ? 'no update for $currentVersion'
          : 'update ${choice.release.version} (${choice.file.target})',
    );
    return choice;
  }

  String? _unverified;
  var _checks = 0;

  /// The newest version the last [check] passed over because its entry
  /// isn't signed by one of the app's keys (or the app's own [verifier]
  /// threw on it), or null. Read it right after [check] returns: it is
  /// null while a check runs and after one that throws.
  ///
  /// With [check] returning null, it tells "up to date" from "this copy
  /// found a newer release it can't verify": a wrong or missing public key
  /// in this build, or a release someone tampered with. Either way, don't
  /// present it as an update to fetch by hand, since a tampered release
  /// would want exactly that: say this copy can't verify it, and that if
  /// it keeps happening the app should be reinstalled from its publisher
  /// (best on "Check now", not as a background notice). The release itself
  /// is never offered or linked to. It may also be set when [check] offered
  /// an older, signed release.
  ///
  /// A file whose entry can't be read at all (a malformed signature, a
  /// manifest of an unknown schema) counts as no file for this system, so
  /// it isn't reported here.
  String? get unverifiedVersion => _unverified;

  /// The repository's releases list on GitHub, for a link the person can
  /// always use (whenever the updater can't help); null when [source] isn't
  /// a [GitHubReleaseSource].
  ///
  /// Its address is built from the app's own `owner` and `repo`, never
  /// from release data, so a release can't change where it leads. Its
  /// content isn't vetted: it lists every release, a tampered one included.
  /// An app with its own website may prefer that.
  Uri? get releasesPage => switch (source) {
    GitHubReleaseSource(:final owner, :final repo) => Uri.https(
      'github.com',
      '/$owner/$repo/releases',
    ),
    _ => null,
  };

  /// The trusted, checked file for [choice] in the updates folder: the
  /// signature first, then the download (resumed if a part is there), then
  /// its size and hash.
  Future<File> download(
    UpdateChoice choice, {
    void Function(int got, int total)? onProgress,
  }) async {
    final fetcher = UpdateFetcher(
      downloader: downloader,
      verifier: verifier,
      folder: await _updatesFolder(),
    );
    final file = await fetcher.fetch(choice, onProgress: onProgress);
    _log('downloaded ${choice.file.name}');
    return file;
  }

  /// Whether the installer can install now.
  Future<InstallReadiness> readiness() => installer.readiness();

  /// Opens the setting [InstallNeedsPermission] needs.
  Future<bool> openSettings() => installer.openSettings();

  /// Installs [file], the download of [choice]. The pending install is
  /// noted first, so the next start's [confirmStart] can tell whether it
  /// landed. With [InstallMode.now] on desktop the app quits here.
  Future<InstallStart> install(
    UpdateChoice choice,
    File file, {
    InstallMode mode = InstallMode.now,
  }) async {
    // Checked again here: an app with its own flow may hand over a choice
    // that never went through download().
    if (!await verifier.verify(choice.release, choice.file)) {
      throw const UpdateFailure(
        UpdateStage.signature,
        'not signed by a trusted key',
      );
    }
    switch (await installer.readiness()) {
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
    final store = await _store();
    final previous = await store.load();
    await recordInstall(
      store,
      version: choice.release.version,
      target: choice.file.target,
      fileName: p.basename(file.path),
    );
    try {
      _log('installing ${choice.release.version} (${mode.name})');
      final start = await installer.install(file, choice.file, mode: mode);
      _forgetIfCancelled(choice.release.version, previous);
      return start;
    } on UpdateFailure {
      // The installer refused before starting: the note would be wrong.
      if (previous == null) {
        await store.clear();
      } else {
        await store.save(previous);
      }
      rethrow;
    }
  }

  StreamSubscription<InstallResult>? _outcome;

  // An installer that reports back (Android): the person cancelling the
  // system's box means nothing was installed, so the note goes and the
  // next start doesn't count a failed attempt. A failure stays noted.
  void _forgetIfCancelled(String version, PendingInstall? previous) {
    unawaited(_outcome?.cancel());
    _outcome = installer.results.listen((result) async {
      if (result.outcome == InstallOutcome.waitingForPerson) return;
      unawaited(_outcome?.cancel());
      _outcome = null;
      if (result.outcome != InstallOutcome.cancelled) return;
      try {
        final store = await _store();
        if ((await store.load())?.version != version) return;
        if (previous == null) {
          await store.clear();
        } else {
          await store.save(previous);
        }
        _log('the install of $version was cancelled');
      } catch (e) {
        _log('forgetting the cancelled install failed: $e');
      }
    });
  }

  /// Call once, early at start: whether the last install landed.
  /// [StartInstalled] also tells the installer the new version started (an
  /// installer that kept the old copy removes it) and removes the file it
  /// downloaded for that install, no longer needed. After
  /// a [StartFailed] with two attempts or more, offer [openManually]; its
  /// download is kept for that.
  Future<StartCheck> confirmStart() async {
    final store = await _store();
    // Read first: a landed install clears the note.
    final pending = await store.load();
    final check = await checkAfterStart(store, currentVersion: currentVersion);
    if (check is StartInstalled) {
      try {
        await installer.confirmStarted();
      } catch (e) {
        _log('confirming the start failed: $e');
      }
    }
    // A download still held by its installer when the new version started
    // (Inno can reopen the app before it has quite exited) is noted with
    // its size and time, and removed at a later start only while it is
    // still that file: a newer download may have reused the name.
    final waiting = check is StartInstalled ? null : pending?.fileName;
    final kept = <String, _Leftover>{};
    for (final leftover in await _leftovers()) {
      // The file a pending install still needs stays.
      if (leftover.name == waiting) continue;
      if (!await _removeLeftover(leftover)) kept[leftover.name] = leftover;
    }
    final landed = check is StartInstalled ? pending?.fileName : null;
    if (landed != null && !await _removeDownload(landed)) {
      final held = await _leftoverOf(landed);
      if (held != null) kept[landed] = held;
    }
    await _keepLeftovers(kept.values.toList());
    return check;
  }

  static const _recoveryName = 'pending-install.json';
  static const _leftoversName = 'leftover-downloads.json';

  Future<File> _leftoversFile() async =>
      File(p.join((await _updatesFolder()).path, _leftoversName));

  Future<List<_Leftover>> _leftovers() async {
    try {
      final file = await _leftoversFile();
      if (!await file.exists()) return const [];
      final json = jsonDecode(await file.readAsString());
      return [
        if (json is List)
          for (final entry in json)
            if (entry case {
              'name': final String name,
              'size': final int size,
              'modified': final int modified,
            } when isValidFileName(name))
              (name: name, size: size, modified: modified),
      ];
    } catch (e) {
      _log('reading the leftover downloads failed: $e');
      return const [];
    }
  }

  // Written to a temporary file first and renamed, like the pending note:
  // a crash never leaves half a note.
  Future<void> _keepLeftovers(List<_Leftover> leftovers) async {
    try {
      final file = await _leftoversFile();
      if (leftovers.isEmpty) {
        if (await file.exists()) await file.delete();
        return;
      }
      await file.parent.create(recursive: true);
      final temp = File('${file.path}.tmp');
      await temp.writeAsString(
        jsonEncode([
          for (final l in leftovers)
            {'name': l.name, 'size': l.size, 'modified': l.modified},
        ]),
        flush: true,
      );
      await temp.rename(file.path);
    } catch (e) {
      _log('noting the leftover downloads failed: $e');
    }
  }

  // The download [fileName] as it is now, or null when there is none (or it
  // can't be looked at: the start never fails over a leftover).
  Future<_Leftover?> _leftoverOf(String fileName) async {
    try {
      final path = p.join((await _updatesFolder()).path, fileName);
      final stat = await FileStat.stat(path);
      if (stat.type != FileSystemEntityType.file) return null;
      return (
        name: fileName,
        size: stat.size,
        modified: stat.modified.millisecondsSinceEpoch,
      );
    } catch (e) {
      _log('looking at ${p.basename(fileName)} failed: $e');
      return null;
    }
  }

  // Removes [leftover] while its name still holds that same file; never the
  // working files beside it, which may be a newer download's. True when the
  // note can forget it.
  Future<bool> _removeLeftover(_Leftover leftover) async {
    try {
      if (await _leftoverOf(leftover.name) != leftover) return true;
      final path = p.join((await _updatesFolder()).path, leftover.name);
      await File(path).delete();
      return true;
    } on FileSystemException catch (e) {
      _log('could not remove ${leftover.name}: ${e.message}');
      return false;
    } catch (e) {
      _log('removing a leftover download failed: $e');
      return false;
    }
  }

  // Only a file this package downloaded, and the downloader's working
  // files beside it: never anything else in the folder, which an app may
  // have pointed somewhere shared. True when none of them is left.
  Future<bool> _removeDownload(String fileName) async {
    if (!isValidFileName(fileName)) return true;
    try {
      final path = p.join((await _updatesFolder()).path, fileName);
      var gone = true;
      for (final leftover in [
        path,
        '$path.part',
        '$path.part.json',
        '$path.part.json.tmp',
      ]) {
        final file = File(leftover);
        try {
          if (await file.exists()) await file.delete();
        } on FileSystemException catch (e) {
          gone = false;
          _log('could not remove ${p.basename(leftover)}: ${e.message}');
        }
      }
      return gone;
    } catch (e) {
      _log('removing the download failed: $e');
      return false;
    }
  }

  /// Hands [file] (or, without one, the release page) to the person to
  /// install by hand: the fallback after failures. When this install can't
  /// be updated by the app (a store, a package manager), only the release
  /// page is opened, never a file. Desktop only: on Android it throws
  /// [UpdateFailure]; open `choice.release.page` with the app's own link
  /// opener there.
  Future<InstallStart> openManually(UpdateChoice choice, [File? file]) async {
    final manual = _manual;
    final installable = (await installer.readiness()) is! InstallUnsupported;
    if (file != null && installable) {
      return manual.install(file, choice.file);
    }
    final page = choice.release.page;
    if (page == null) {
      throw const UpdateFailure(UpdateStage.install, 'no release page');
    }
    await manual.open(page.toString());
    return InstallStart.handedToPerson;
  }

  /// Shows a waiting system box again (older Android).
  Future<bool> reopenPending() => installer.reopenPending();

  /// How installs that report back end (Android).
  Stream<InstallResult> get results => installer.results;

  /// Stops a download in progress, keeping its bytes (call it when the app
  /// quits).
  Future<void> cancel() => downloader.cancelAll();
}

// A download its installer still held, as it was then: removed later only
// while its name still holds that same file.
typedef _Leftover = ({String name, int size, int modified});
