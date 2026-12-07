# app_self_update

Signed self-updates for Flutter apps distributed outside the stores, with
no paid certificate.

It picks the right release for this computer from GitHub (or your own
source), checks the file's Ed25519 signature against keys your app ships,
downloads it with resume, checks its size and SHA-256, and installs it by
itself on Windows, Android, Linux and macOS. It shows no UI: your app keeps
its own notice, buttons and timing.

> **What it handles.** Each platform has its own way in (see "Platform
> support"): a per-user Inno Setup installer on Windows, the APK on Android
> (no tap on Android 12+ when unattended), a `.tar.gz` folder install or an
> AppImage on Linux, the `.app` from a `.dmg` on macOS. Anything a store or
> a package manager installed is left to it: `readiness()` says so.

## When to use it

- **Your app ships outside the stores** (a Windows installer, a macOS
  `.dmg`, a Linux tarball, a sideloaded APK) and should update itself
  safely.
- **You want updates nobody can swap.** Each file's signature covers your
  app id, its target, version, SHA-256 and size, so a release can't be
  replaced, moved onto another system's file or replayed for another app.
  Anyone who can change a release can change a checksum file next to it, so
  a bare `SHA256SUMS.txt` is only an explicit, weak choice.
- **Downloads that don't start over**, through
  [`steadfast_downloader`](https://pub.dev/packages/steadfast_downloader):
  resume after any interruption, a wrong file refused before it is saved,
  mirrors tried in order.
- **The right file for each computer**: Windows x64 or ARM64, Apple Silicon
  or Intel, Linux x64 or ARM64, each Android processor.

To only *tell* people about an update, with a card that can force it, use
[`remote_update_gate`](https://pub.dev/packages/remote_update_gate); the two
work together (see "Use together").

## Platform support

| | Finds, verifies, downloads | Installs by itself |
|---|---|---|
| Windows | yes | yes: a per-user Inno Setup installer, silent |
| Android (sideloaded) | yes | yes: no tap on Android 12+ when unattended, Android's own box otherwise (see "Android") |
| Linux | yes | yes: a folder install from a `.tar.gz`, or an AppImage (see "Linux") |
| macOS | yes | yes: the `.app` from a `.dmg`, no paid certificate needed (see "macOS") |
| iOS, web | no | never: neither allows an app to install itself |
| Store or package-manager installs | — | never: `readiness()` says `InstallUnsupported` |

## Install

```yaml
dependencies:
  app_self_update: ^0.2.1
```

## Quick start

```dart
import 'package:app_self_update/app_self_update.dart';
import 'package:package_info_plus/package_info_plus.dart';

final info = await PackageInfo.fromPlatform();
final updater = AppSelfUpdate.github(
  owner: 'me',
  repo: 'my_app',
  appId: 'my_app',                      // part of every signature
  publicKeys: [mainKey, backupKey],     // base64; any of them verifies
  currentVersion: info.version,         // "1.2.0", without the build number
  quit: myApp.quit,                     // your app's own shutdown
  windowsSwitches: ['/UPDATE'],         // your installer's own switches
);

// Once, early at start: did the last install land?
switch (await updater.confirmStart()) {
  case StartInstalled(:final version):
    showUpdatedNotice(version);
  case StartFailed(:final pending) when pending.attempts >= 2:
    offerManualInstall();               // see openManually
  default:
    break;
}

// Whenever you check (every few hours at most):
final UpdateChoice? update;
try {
  update = await updater.check(skipped: prefs.skippedVersion);
} on UpdateFailure catch (e) {
  showCouldNotLook(e.retryAt);          // offline or rate limited: not "up to date"
  return;
}
if (update == null) {
  // Up to date, unless this copy found a newer release its keys don't
  // verify (a wrong key in this build, or a tampered release). Never
  // offered, and not an update to fetch by hand either: say this copy
  // can't verify it, and to reinstall from you if it keeps happening.
  if (updater.unverifiedVersion != null) showCannotVerify();
  return;
}

// Show your own notice; when the person agrees:
if (await updater.readiness() is InstallUnsupported) {
  // A store's, a package manager's, a copy run from a disk image: nothing
  // to download, the release page instead.
  await updater.openManually(update);
  return;
}
try {
  final file = await updater.download(
    update,
    onProgress: (got, total) => setProgress(got / total),
  );
  await updater.install(update, file);  // the app quits; the installer reopens it
} on UpdateFailure catch (e) {
  showError(e.stage);                   // your own words for each stage
}
```

`quit` must end the app through its own shutdown: never call `dart:io`'s
`exit()` from a Flutter desktop app. Call `updater.cancel()` in your quit
path so a download in progress keeps its bytes.

### What can happen

- **`check`** returns null when there's nothing newer (or no signed file
  for this system), or when `currentVersion` isn't a version. A release
  whose entry isn't signed by one of your keys (or that your own
  `verifier` throws on) is passed over with a log line, so the newest
  signed one is offered instead: nobody is offered an update that would
  be refused at install. When the
  releases can't be read (offline, rate limited, GitHub answering an
  error), it throws `UpdateFailure` at `UpdateStage.check`, with `retryAt`
  for a rate limit: a "Check now" button can say "couldn't reach GitHub"
  instead of "up to date", and a background check can just wait for the
  next one.
- **`unverifiedVersion`** tells a null `check` apart: "up to date", or
  "this copy found a newer release none of your keys verifies". That
  second one is a wrong or missing public key in your build, or a release
  someone tampered with, and the two look the same from inside the app.
  So don't present it as an update to fetch by hand (a tampered release
  wants exactly that): say this copy can't verify it, and to reinstall
  from you if it keeps happening, best on "Check now" rather than as a
  background notice. Never link to that release or offer the gate's link
  for it. Read it right after `check` returns.
- **`releasesPage`** is the repository's releases list for
  `AppSelfUpdate.github`, its address built from your `owner` and `repo`,
  never from release data. Its content isn't vetted (it lists every
  release), so your own website is the better place to send people for a
  reinstall, if you have one. Keep a plain link to one of them in your
  app, one that doesn't depend on `check`: the way out when the updater
  itself can't help (a bug in the version people run can only be fixed by
  an update). Open it with whatever your app opens links with.
- **`AppSelfUpdate.github(clientFactory: …)`** (a proxy, your own
  certificates) serves the release list and, unless you pass your own
  `downloader`, the download too.
- **`download`** checks the signature before a byte is fetched, and refuses a
  file of the wrong size before it is kept.
- **`readiness()`** says whether this install can update itself:
  - `InstallReady`;
  - `InstallNeedsPermission`: Android's "Install unknown apps", which
    `openSettings()` opens;
  - `InstallUnsupported(reason)`: installed by a store, a package manager,
    for all users in Program Files, not by your Inno Setup installer, or the
    package can't tell. Then only notify.
- **`install(update, file, mode:)`** checks the signature again, then:
  - `InstallMode.now` (the default): the installer starts, the app quits,
    the installer reopens it;
  - `InstallMode.onQuit`: when your app is quitting anyway; nothing reopens.
- **`confirmStart()`** at the next start:
  - `StartInstalled(version)`;
  - `StartFailed(pending)`, reported once: the old version still runs, for
    example because SmartScreen or Smart App Control blocked the installer.
    `pending.attempts` counts the tries.
  - `StartNothing`.
- **`openManually(update, file)`** hands the file (or, without one, the
  release page) to the person: the fallback after failures. For an install
  the app can't update (a store, a package manager) it opens only the page.
  Desktop only: on Android, open `update.release.page` (or `releasesPage`)
  with your app's own link opener.

Every failure throws `UpdateFailure` with a stage: `signature`, `download`
(with the file's `host`), `size`, `sha256`, `permission`, `unsupported`,
`install`, `space` or `cancelled`. Its `reason` is for logs. New stages (and
new `InstallKind` values) may come in later versions, so an exhaustive
`switch` over them should keep a default.

## Building blocks

`AppSelfUpdate` is built from parts you can use alone, for an updater of
your own (`package:app_self_update/core.dart` has them all without
Flutter):

| Part | What it does |
|---|---|
| `ReleaseSource`, `GitHubReleaseSource` | lists releases; implement it for your own server |
| `findUpdate` | the newest release newer than yours with a file for one of your targets, across recent releases; `accept` passes one over (the facade checks the signature there) |
| `currentTargets()` | this computer's targets, best first |
| `Ed25519Verifier`, `appReleaseMessage` | the signature check; pass your own message builder to keep an existing scheme |
| `UpdateFetcher`, `ReleaseDownloader`, `SteadfastReleaseDownloader` | signature, then download, then size and hash |
| `UpdateInstaller`, `WindowsInnoInstaller`, `LinuxFolderInstaller`, `AppImageInstaller`, `MacAppInstaller`, `ManualInstaller`, `installerForPlatform` | installing, one interface for every platform (`AndroidApkInstaller` needs Flutter, so it comes from `app_self_update.dart` only) |
| `detectInstallKind` | per-user, per-machine, store, package manager, AppImage, portable or translocated |
| `UpdateRecoveryStore`, `recordInstall`, `checkAfterStart` | did the install land? |
| `SigningKey`, `signFile` | signing, for your own tools |

## Releases: `release.json`

Each release carries its signed file list as an asset, `release.json`:

```json
{
  "schema": 1,
  "files": {
    "windows-x64": {
      "name": "MyApp-Setup-1.3.0.exe",
      "sha256": "…64 lowercase hex…",
      "size": 41234567,
      "signature": "…base64, 64 bytes…",
      "mirrors": ["https://mirror.example/MyApp-Setup-1.3.0.exe"]
    }
  }
}
```

- `files` keys are full targets (`windows-x64`, `windows-arm64`,
  `macos-universal`, `macos-arm64`, `linux-x64`, `android-arm64-v8a`, …),
  and each key is part of its signature.
- A release is offered when it has a file for one of your targets; a release
  for some systems only never hides an older one that has yours.
- A file entry that is malformed in any way is left out; a manifest with an
  unknown `schema` is ignored. `mirrors` aren't signed: the size and hash
  decide. `keyId`, if present, is only a hint: every key is still tried.
- The signed bytes for a file are
  `<appId>-release:v1\n<target>\n<version>\n<sha256>\n<size>` (no newline at
  the end).

## Signing releases

The signing tool runs on your own computer:

```sh
# Once: a key, protected by a passphrase it asks for. Ship the printed
# public key in your app; keep the key file off any repository, and a
# backup off this computer.
dart run app_self_update:sign new-key --key release/keys/main.key

# Add or change the passphrase of a key (an older key without one, say):
dart run app_self_update:sign passphrase --key release/keys/main.key

# Sign local files into release.json, then upload it with the release:
dart run app_self_update:sign sign --key release/keys/main.key \
  --app my_app --version 1.3.0 --manifest release.json \
  --file windows-x64=build/MyApp-Setup-1.3.0.exe

# Or sign a GitHub draft release in place (needs the GitHub CLI, gh):
dart run app_self_update:sign sign-github --key release/keys/main.key \
  --app my_app --repo me/my_app --tag v1.3.0 \
  --file windows-x64=MyApp-Setup-1.3.0.exe
```

`sign` writes a fresh `release.json`; pass `--merge` to add files of the
same release to one you already started (an old one would keep entries signed
for its own version). `sign-github` refuses a release that is already
published, checking again just before it uploads; for a repository that
releases several apps, `--tag-prefix app-v` reads `app-v1.3.0` as 1.3.0, as
`AppSelfUpdate.github(tagPrefix: 'app-v')` does. Targets and file names are
checked with the same rules the reader uses, so nothing is signed that apps
would skip. `new-key` never overwrites a key, and on Linux and macOS makes it
readable by its owner only.

**The passphrase.** A key file holds the key encrypted with
XChaCha20-Poly1305 under a key derived from your passphrase with Argon2id
(64 MiB, 3 passes, 4 lanes: about half a second to open), so a copied file
is useless without the passphrase. The tool asks for it without echo; where
there is no terminal (CI), set `APP_SELF_UPDATE_KEY_PASSPHRASE` (and, for
`passphrase`, the new one in `APP_SELF_UPDATE_NEW_KEY_PASSPHRASE`), never a
command-line argument. A passphrase has 8 characters at least, from the
English keyboard only: a Windows console and an environment variable carry
other letters differently. It never assumes there is none: `--no-passphrase`
says so, and signing with an unprotected key prints a warning. A wrong
passphrase, or a key file someone changed, is refused. In code:
`SigningKey.read(path, passphrase: ...)` and `key.export(passphrase: ...)`.

**Keys.** Ship two public keys: a main one and a backup whose private half
lives off your computer. To rotate, ship the new public key in one release,
sign with it from the next, drop the old one in the one after. A lost key
can't be recreated; a leaked one is dropped at once.

## Use together with `remote_update_gate`

[`remote_update_gate`](https://pub.dev/packages/remote_update_gate) shows
the card (optional or forced, held even offline) and this package installs:

1. The gate checks your server, or GitHub with its `GitHubUpdateSource`
   (`package:remote_update_gate/github.dart`), and shows its card.
2. Draw the card with the gate's `cardBuilder`, and on "Update now" call
   `updater.check()`, `download()` and `install()` instead of opening the
   link. Keep the gate's link as the fallback when there is no signed file
   for this computer or `readiness()` is `InstallUnsupported`, but never
   when `updater.unverifiedVersion` is set (after `check()` returned null,
   or is that same version): the gate's link is that release's own file,
   which failed its signature. Say this copy can't verify it instead
   (the example's `update_flow.dart` shows both).

Forced updates are the gate's: it reads a hidden marker in the release
notes, `<!-- update: {"minimumVersion": "1.2.0"} -->`. This package doesn't
act on it; it only removes it from the notes it hands you.

The [example](example/) is a Windows app built this way, with an Inno Setup
script and the steps to try a real update from a test repository.

## Android

For apps installed **outside Google Play** (an APK from your site or
GitHub). Google Play forbids an app updating itself, so `readiness()` says
`InstallUnsupported` for an app Play installed.

Declare the two install permissions in your app's
`android/app/src/main/AndroidManifest.xml` (the package doesn't merge them,
so a Play build of the same app never carries them):

```xml
<uses-permission android:name="android.permission.REQUEST_INSTALL_PACKAGES" />
<uses-permission android:name="android.permission.UPDATE_PACKAGES_WITHOUT_USER_ACTION" />
<!-- Only for the optional notices (Android 13+ asks at runtime): -->
<uses-permission android:name="android.permission.POST_NOTIFICATIONS" />
```

- **The first time**, Android asks the person to allow "Install unknown
  apps" for your app: `readiness()` is `InstallNeedsPermission` and
  `openSettings()` opens that page.
- **`InstallMode.now`** (the person tapped Update): Android's own box opens,
  and offers to open the new version once it's installed.
- **`InstallMode.onQuit`** (unattended, say while your app is in the
  background): no tap on Android 12+, when the new APK targets a recent
  enough SDK (Android 12 needs 29, 13 needs 30, 14 needs 31, 15 needs 33,
  16 needs 34, and the floor rises each year). Older Android, Samsung's Auto
  Blocker and some phones ask anyway: `results` then says
  `InstallOutcome.waitingForPerson`, and `reopenPending()` opens the box.
  Xiaomi's MIUI and HyperOS refuse it outright ("Permission denied"):
  `results` says `InstallOutcome.failed` (its reason starts "refused without
  asking"), and the "ready" notice opens your app, where installing with
  `InstallMode.now` shows Android's box.
- **Android ends your app** while it replaces it, and doesn't reopen it.
  Give the installer notices so the person can (the "updated" notice shows
  even on phones that hold back `MY_PACKAGE_REPLACED`, such as Xiaomi's
  without Autostart):

```dart
final updater = AppSelfUpdate.github(
  // …
  installer: Platform.isAndroid
      ? AndroidApkInstaller(
          notices: () => AndroidUpdateNotices(
            channelName: l10n.updatesChannel,
            readyTitle: l10n.updateReady,     // Android wants its box tapped
            readyText: l10n.tapToInstall,
            updatedTitle: l10n.appUpdated,    // after the update: opens the app
          ),
        )
      : null,
);
```

- **One installer for the app's life.** The newest `AndroidApkInstaller`
  used gets the results; `dispose()` one you no longer need, and with none
  left the notices take over again (an install waiting for its box still
  reaches the person).
- **Releases**: one APK per processor (`android-arm64-v8a`,
  `android-armeabi-v7a`, `android-x86_64`) and/or a universal one
  (`android`); `currentTargets()` tries this processor's first. Give every
  APK the same `versionCode`, or a later universal one is refused as a
  downgrade.
- **Signing**: Android installs an update only when it's signed with the
  same key as the installed app. The package checks the APK is your app's
  (its package name) before Android's own checks.
- **Developer verification** (Google, 2026–2027): on devices where it
  applies, an app whose package isn't registered can only be updated with
  the person's "advanced flow" or adb. Register your package.

## Linux

Two kinds of install update themselves; anything else (a `.deb`, `.rpm`,
Flatpak, Snap, or a copy under `/usr` or `/opt` the person can't write) is
`InstallUnsupported`: its package manager updates it.

- **A folder install** (`LinuxFolderInstaller`): your app runs from a folder
  the person can write, such as `~/.local/share/my_app/app` put there by
  your own install script. Release a `.tar.gz` (target `linux-x64`,
  `linux-arm64`) holding a folder with your Flutter bundle: an executable
  named like the one that runs, beside `lib/` and `data/` (anything else
  you ship goes along). While your app runs, the tarball is checked (no
  absolute paths, no `..`, no links leaving the folder, size caps) and
  unpacked beside the app's folder; once your app has quit, a small helper
  swaps the folders, puts the old one back if that fails, and reopens the
  app. The path doesn't change, so `.desktop` files and autostart entries
  keep working. A build folder (`build/linux/…`) never updates itself.
- **An AppImage** (`AppImageInstaller`): `$APPIMAGE` is replaced by the new
  one. Release it under its own target (`linux-x64-appimage`, …):
  `currentTargets()` gives those on an AppImage, so a tarball is never
  swapped in for one. Keep the file name the same between versions (the
  package does), so launchers that integrated it keep working.

The old copy stays beside the new one (`.<name>.old`) until the new version
calls `confirmStart()`. Your app's single-instance lock, if it has one, is
fine: the helper waits for the old process to end before reopening.

Install with `InstallMode.onQuit` when the person quits your app, never as
the session ends (logout, shutdown): the system may end the helper between
its two moves, and the app would then only be found at `.<name>.old`.

## macOS

`MacAppInstaller` replaces your `.app` with the one in the release's `.dmg`
(targets `macos-arm64`, `macos-x64`, `macos-universal`), **without a paid
Developer ID**:

- A file your app downloads itself carries no quarantine, so Gatekeeper
  lets an ad-hoc signed app (Flutter's default signing) swapped in open
  without a word. The copy is made with `ditto --noqtn` and checked with
  `codesign --verify --deep --strict` before anything is swapped.
- The `.dmg` must hold an `.app` with the same name and the same
  `CFBundleIdentifier` as the running one.
- **Turn App Sandbox off** (`com.apple.security.app-sandbox` false in
  `macos/Runner/Release.entitlements`): a sandboxed app can't replace
  itself. With the hardened runtime and an ad-hoc signature, also set
  `com.apple.security.cs.disable-library-validation`, or the swapped app
  can't load its frameworks.
- Not for an app run from the disk image itself, one macOS translocated
  (opened from Downloads without being moved: the person moves it to
  Applications), one from the Mac App Store, or one owned by another user
  (an admin copy in /Applications): those are `InstallUnsupported`.
- Without a stable signing identity, macOS treats each update as a new app
  for its privacy permissions: the person may be asked again (microphone,
  notifications, …). A Developer ID avoids that.
- Your app's quit must really end it (not close to the menu bar): the
  helper waits for the process to end, then reopens the app with `open`.
- As on Linux, never install as the session ends (logout, shutdown).

## Inno Setup (Windows)

The installer must:

- install per user (`PrivilegesRequired=lowest`), so no administrator is
  asked, into `%LOCALAPPDATA%\Programs\…` (`{autopf}` does this for a
  per-user install). The package recognises such an install by Inno's
  `unins000.dat` beside the app; anywhere else, `readiness()` is
  `InstallUnsupported`, so a copy run from a build folder never updates
  itself;
- wait for the running app to close (an `AppMutex`, or a wait in `[Code]`);
- reopen the app after a silent update, unless told not to.

With `windowsSwitches: ['/UPDATE']` and
`windowsUnattendedSwitches: ['/NORELAUNCH']`:

```iss
[Setup]
PrivilegesRequired=lowest
DefaultDirName={autopf}\MyApp

[Run]
Filename: "{app}\my_app.exe"; Flags: nowait postinstall skipifsilent
Filename: "{app}\my_app.exe"; Flags: nowait; Check: ShouldRelaunch

[Code]
function HasSwitch(const Name: String): Boolean;
var I: Integer;
begin
  Result := False;
  for I := 1 to ParamCount do
    if CompareText(ParamStr(I), Name) = 0 then Result := True;
end;

function ShouldRelaunch: Boolean;
begin
  Result := HasSwitch('/UPDATE') and not HasSwitch('/NORELAUNCH');
end;

function InitializeSetup: Boolean;
var Waited: Integer;
begin
  Result := True;
  // The app holds this mutex while it runs.
  if HasSwitch('/UPDATE') then
  begin
    // The app is quitting to update: wait up to 30 seconds.
    Waited := 0;
    while CheckForMutexes('MyApp.SingleInstance') do
    begin
      if Waited >= 60 then begin Result := False; Exit; end;
      Sleep(500);
      Waited := Waited + 1;
    end;
  end
  else
    // Run by hand: the app may only be hidden in the tray, so ask.
    while CheckForMutexes('MyApp.SingleInstance') do
      if WizardSilent or (MsgBox('Quit MyApp (in the tray too), then click OK.',
          mbError, MB_OKCANCEL) = IDCANCEL) then
      begin
        Result := False;
        Exit;
      end;
end;
```

Wait only for `/UPDATE`: an installer run by hand while the app sits in the
tray would otherwise wait 30 seconds and quit without a word. Inno's own
`CloseApplications` can't help a tray app whose close button only hides it.

An installer the app downloads itself carries no Mark-of-the-Web, so
SmartScreen shouldn't interrupt a silent update; only the first install
from a browser warns.

Make sure your app's quit ends cleanly. A crash as it quits doesn't break an
update, but slows it: Windows Error Reporting keeps a crashed process alive
for about 12 seconds, and the installer waits for it. One app quitting with
`window_manager`'s `destroy()` and Flutter's stock runner crashed in
`flutter_windows.dll` on every quit; destroying the window explicitly after
the runner's message loop, instead of leaving it to destructors, fixed it.

## Security

- **Checked before a byte is downloaded**: the signature. **Before the file
  is kept**: its size and SHA-256. **Just before it runs**: size and
  SHA-256 again, since it may have waited in the folder for days.
- **The file lives in your app's own folder**
  (`<application support>/updates`), never a shared or temporary one.
- **`Ed25519Verifier` throws when no key is valid**, so a misconfigured app
  trusts nothing; `HashOnlyVerifier` is the explicit weak choice for
  releases not signed yet.
- **Never ship a token.** Public repositories only.

## Notes

- GitHub allows 60 requests an hour per address without a token. Check every
  few hours at most; a `GitHubReleaseCache` saves bandwidth (a `304` still
  counts without a token).
- Few dependencies, so it fits into your app: no `package_info_plus` (you
  pass the version), no `url_launcher`, no `win32`.
- Releases are compared as dotted versions: `currentVersion` `1.2.0` against
  tags `v1.3.0` or `1.3.0`. Tags that aren't versions are skipped.

## Roadmap

- A portable zip on Windows (unpack and swap, as on Linux).
- A `.zip`-ed `.app` on macOS, beside the `.dmg`.

## License

MPL-2.0, © 2026 Kiritex.
