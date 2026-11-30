# Example

A Windows app that checks GitHub once a day, asks the person, and installs
silently.

```dart
import 'package:app_self_update/app_self_update.dart';

late final AppSelfUpdate updater;

Future<void> setUpUpdates({
  required String runningVersion,
  required Future<void> Function() quitApp,
}) async {
  updater = AppSelfUpdate.github(
    owner: 'me',
    repo: 'my_app',
    appId: 'my_app',
    publicKeys: ['<main key, base64>', '<backup key, base64>'],
    currentVersion: runningVersion,
    quit: quitApp,
    windowsSwitches: ['/UPDATE'],
    windowsUnattendedSwitches: ['/NORELAUNCH'],
  );
  final start = await updater.confirmStart();
  if (start is StartInstalled) {
    print('Updated to ${start.version}');
  }
}

Future<void> checkForUpdate(Future<bool> Function(UpdateChoice) ask) async {
  try {
    // Throws at UpdateStage.check when GitHub can't be read: not "up to date".
    final update = await updater.check();
    if (update == null || !await ask(update)) return;
    if (!(await updater.readiness()).isReady) return; // notify only
    final file = await updater.download(update);
    await updater.install(update, file);
  } on UpdateFailure catch (failure) {
    print('Update failed at ${failure.stage.name}: ${failure.reason}');
  }
}
```

Signing a release before publishing it:

```sh
dart run app_self_update:sign sign-github --key release/keys/main.key \
  --app my_app --repo me/my_app --tag v1.3.0 \
  --file windows-x64=MyApp-Setup-1.3.0.exe
```
