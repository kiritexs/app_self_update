# Changelog

## 0.2.1

- `AppSelfUpdate.unverifiedVersion`: the newest version the last `check()`
  passed over because none of the app's keys verifies it (or the app's own
  verifier threw on it), or null. A `check()` returning null no longer
  looks the same for "up to date" and "this copy found a newer release it
  can't verify" (a wrong or missing public key in the build, or a tampered
  release). The app can say so, without presenting it as an update to
  fetch by hand; the unverified release itself is still never offered or
  linked to. Only the check started last sets it.
- `AppSelfUpdate.releasesPage`: the repository's releases list for
  `AppSelfUpdate.github`, its address built from the app's own `owner` and
  `repo` (never from release data), or null for another source. A link to
  keep in the app that doesn't depend on `check()`; its content isn't
  vetted, so an app's own website is better when it has one.
- A release tag with a number too large for an integer (`v99999999999999999999`)
  is no longer a version: it is skipped, where it used to make every
  `check()` throw a `FormatException`.
- README and example: the quick start handles `unverifiedVersion`; the
  gate's link is never offered for a release that failed its signature;
  `openManually` is desktop only (on Android, open the page with the app's
  own link opener).

## 0.2.0

Installing by itself on Android, Linux and macOS, not Windows alone.
Checked on real machines: a Xiaomi phone (Android 13), an Arch Linux
desktop, macOS 15, and GitHub's Ubuntu and macOS machines.

**Breaking** (for 0.1.0 apps on Android, Linux and macOS):

- Linux and macOS now install by themselves instead of opening the file for
  the person. The release file must be the kind the installer expects: a
  `.tar.gz` (or, for an AppImage install, an AppImage under its own
  `linux-<arch>-appimage` target) on Linux, a `.dmg` holding an `.app` with
  the same name and bundle identifier on macOS. Anything else is refused at
  install (`UpdateStage.install`).
- An app run as an AppImage now looks for `linux-<arch>-appimage` releases
  only.
- Android now installs (0.1.0 only told the app): declare the two install
  permissions (README, "Android").
- `InstallOutcome` has a new value, `waitingForPerson`: an exhaustive
  `switch` on it needs a case.

- Android installs by itself: `AndroidApkInstaller` (a `PackageInstaller`
  session; no tap on Android 12+ for an unattended install, Android's own
  box when the person asks), with optional "ready" and "updated" notices in
  the app's words. The package is now a Flutter plugin (Kotlin on Android,
  plain Dart on the desktops). The app declares the install permissions
  itself; an app installed from Google Play is unsupported.
- `InstallOutcome.waitingForPerson`: Android wants its box tapped.
- Android, tested on a Xiaomi (Android 13, MIUI): a silent install the phone
  refuses ("Permission denied", ABORTED with no box shown) is a failure with
  the "ready" notice, not a cancel; "updated" shows even when the phone holds
  back `MY_PACKAGE_REPLACED`; each session's outcome is logged
  (`adb logcat -s AppSelfUpdate`).
- Linux installs by itself: `LinuxFolderInstaller` (a checked `.tar.gz`
  unpacked beside the app's folder, swapped once the app has quit, the old
  folder put back if that fails, then reopened) and `AppImageInstaller`
  (the file at `$APPIMAGE` replaced). AppImage releases use their own
  targets (`linux-x64-appimage`). Uses `package:archive`.
- macOS installs by itself: `MacAppInstaller` (the `.app` from a `.dmg`,
  the same bundle identifier, copied with `ditto --noqtn`, verified with
  `codesign`, swapped once the app has quit and reopened), no paid
  Developer ID needed.
- The swap runs in a small `sh` helper after the app has quit; the old copy
  stays until the new version's `confirmStart()`.
- `check()` offers only a release whose entry is signed by one of the
  app's keys: an unsigned or wrongly signed one is passed over (as is one
  an app's own `ReleaseVerifier` throws on), so it is
  never offered daily and then refused at install. `findUpdate` gained an
  `accept` callback for that, and `installerForPlatform` an `executable`.
- macOS: every install goes to `MacAppInstaller`, whose `readiness()`
  names the reason (a copy run from a disk image, a translocated app, the
  Mac App Store, a folder it can't write). It used to be the manual
  installer's "can't tell how it was installed". An app calling
  `install()` on macOS without checking `readiness()` now gets an
  `UpdateFailure` instead of the file opened for the person.

## 0.1.0

- First release. Installs by itself on Windows (a per-user Inno Setup
  install); on macOS and Linux it hands the checked file to the person, and
  on Android it only tells the app. Android's installer is next (0.2).
- `AppSelfUpdate`: check, download, install and confirm in a few lines,
  with defaults for every part; `AppSelfUpdate.github` reads a
  repository's releases.
- `GitHubReleaseSource` and `findUpdate`: the newest release newer than the
  running version with a file for one of the app's targets, across recent
  releases; a list that can't be read (offline, a 20-second timeout,
  GitHub's rate limits, which are waited out) throws `UpdateFailure` at
  `UpdateStage.check` (`retryAt` for a limit), so "couldn't look" is never
  "up to date"; optional ETag cache, keeping good answers only;
  `tagPrefix` for a repository that releases several apps;
  `AppSelfUpdate.github`'s `clientFactory` serves the download too.
- `StartCheck`'s results and `PendingInstall` print readably in a log,
  obfuscated builds included.
- `currentTargets()`: this computer's targets, best first.
- `release.json` (schema 1): signed file entries by full target.
- `Ed25519Verifier`: any of the app's public keys; the signed bytes cover
  the app id, target, version, SHA-256 and size. `HashOnlyVerifier` as an
  explicit, weak choice.
- `UpdateFetcher` on a `ReleaseDownloader` (`SteadfastReleaseDownloader` by
  default): the signature first, then the download with its size, hash and
  mirrors.
- `UpdateInstaller`, one interface for every platform: readiness, install
  now or on quit, results, the health mark. `WindowsInnoInstaller` (a silent
  per-user Inno Setup install, the file checked again just before it runs),
  `ManualInstaller`, `installerForPlatform`, `detectInstallKind`.
- Signing keys protected by a passphrase: Argon2id and XChaCha20-Poly1305
  (`SigningKey.read`/`parse` with `passphrase`, `export`, `KeyProtection`,
  `PassphraseRequired`, `WrongPassphrase`); the tool asks without echo or
  reads `APP_SELF_UPDATE_KEY_PASSPHRASE`, and `passphrase` adds or changes
  one. A plain key still works, with a warning.
- Recovery: `recordInstall`, `checkAfterStart`, `FileRecoveryStore`; once
  the new version starts, `confirmStart` removes the file it downloaded for
  that install (only that one), and one its installer still held then at a
  later start, while its name still holds that same file.
- The signing tool: `dart run app_self_update:sign` (`new-key`,
  `public-key`, `sign`, `sign-github`).
