import 'package:app_self_update/app_self_update.dart';
import 'package:remote_update_gate/remote_update_gate.dart';

/// How [installOffered] ended: a [message] for the person, and whether it
/// is a [problem] (then the browser link is the way on) or news (the app
/// is closing to install, or the installer is open).
typedef UpdateAttempt = ({String message, bool problem});

/// Downloads, checks and installs the update the gate offered ([offered]),
/// for the card and for `--update-now`. A silent install quits the app and
/// reopens it on the new version.
Future<UpdateAttempt> installOffered(
  AppSelfUpdate updater, {
  required String? offered,
  void Function(int got, int total)? onProgress,
}) async {
  UpdateAttempt problem(String message) => (message: message, problem: true);
  UpdateAttempt news(String message) => (message: message, problem: false);
  try {
    final readiness = await updater.readiness();
    if (readiness case InstallUnsupported(:final reason)) {
      return problem('This copy can\'t update itself ($reason).');
    }
    final choice = await updater.check();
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
