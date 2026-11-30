# Changelog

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
