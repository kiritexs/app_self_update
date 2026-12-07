import 'package:app_self_update/app_self_update.dart';
import 'package:remote_update_gate/remote_update_gate.dart';

/// How [installOffered] ended: a [message] for the person, and whether it
/// is a [problem] (then the browser link is the way on) or news (the app
/// is closing to install, or the installer is open). [unverified]: the
/// newer release isn't signed by a key this app trusts, so the gate's link
/// (that release's own file) must not be offered either.
typedef UpdateAttempt = ({String message, bool problem, bool unverified});

/// Downloads, checks and installs the update the gate offered ([offered]),
/// for the card and for `--update-now`. A silent install quits the app and
/// reopens it on the new version.
Future<UpdateAttempt> installOffered(
  AppSelfUpdate updater, {
  required String? offered,
  void Function(int got, int total)? onProgress,
}) async {
  UpdateAttempt problem(String message) =>
      (message: message, problem: true, unverified: false);
  UpdateAttempt news(String message) =>
      (message: message, problem: false, unverified: false);
  try {
    final readiness = await updater.readiness();
    if (readiness case InstallUnsupported(:final reason)) {
      return problem('This copy can\'t update itself ($reason).');
    }
    final choice = await updater.check();
    // A newer release none of the app's keys verifies (a wrong key in this
    // build, or a tampered release): never installed, never linked to, and
    // not announced as an update to fetch by hand either.
    final unverified = updater.unverifiedVersion;
    if (unverified != null && (choice == null || unverified == offered)) {
      return (
        message:
            "This copy found a newer release it can't verify, so it won't "
            'install it. If this keeps happening, reinstall the app from '
            'its publisher.',
        problem: true,
        unverified: true,
      );
    }
    if (choice == null) {
      return problem(
        'No signed file for this computer in the newest releases.',
      );
    }
    // The gate offers the newest release with an installer; the updater,
    // the newest with a signed one. Installing an older one could leave a
    // forced update forced for good, so the browser takes over.
    if (offered != null && versionLt(choice.release.version, offered)) {
      return problem(
        'Version $offered has no signed file for this computer '
        '(the newest signed one is ${choice.release.version}).',
      );
    }
    final file = await updater.download(choice, onProgress: onProgress);
    return switch (await updater.install(choice, file)) {
      InstallStart.quitting => news('Closing to install.'),
      InstallStart.started => news('The update is being installed.'),
      InstallStart.waitingForPerson || InstallStart.handedToPerson => news(
        'The installer is open: finish the update there.',
      ),
    };
  } on UpdateFailure catch (failure) {
    return problem('Stopped at ${failure.stage.name}: ${failure.reason}');
  } catch (e) {
    return problem('Stopped: $e');
  }
}
