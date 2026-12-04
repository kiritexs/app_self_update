# Self-update example (Windows)

A small Windows app that updates itself from GitHub Releases, using the
packages together:

- `remote_update_gate` tells: `GitHubUpdateSource` finds the newest release
  and shows the optional or forced card;
- `app_self_update` trusts and installs: "Update now" downloads the signed
  installer (through `steadfast_downloader`, with resume), checks its
  signature, size and hash, installs it silently and reopens the app.

The home page shows the version, whether this copy can update itself, and a
log of both packages, so a failed step says where it stopped.

The `android/` folder hosts the package's Android side for building it and
running its Kotlin unit tests (`cd android`, then
`gradlew :app_self_update:testDebugUnitTest`); the walkthrough below is
Windows'. Android's setup is in the package README ("Android"), and Linux
and macOS are covered by `test/real_os` in the package.

## Try a real update

You need Flutter, [Inno Setup 6](https://jrsoftware.org/isinfo.php), the
[GitHub CLI](https://cli.github.com/) signed in, and a **public** repository
for the test releases (private ones can't be read without a token).

0. **Until 0.1.1 is on pub.dev** (`remote_update_gate` and
   `steadfast_downloader`), point at local copies with a
   `pubspec_overrides.yaml` in this folder (git-ignored):

   ```yaml
   dependency_overrides:
     remote_update_gate:
       path: <path to>/remote_update_gate
     steadfast_downloader:
       path: <path to>/steadfast_downloader
   ```

1. **Keys.** In this folder:

   ```powershell
   dart run app_self_update:sign new-key --key release\keys\main.key
   dart run app_self_update:sign new-key --key release\keys\backup.key
   dart run app_self_update:sign public-key --key release\keys\main.key
   dart run app_self_update:sign public-key --key release\keys\backup.key
   ```

   Each `new-key` asks for a passphrase (twice); `sign` and
   `sign-github` ask for it again. `release\` is git-ignored. Keep the
   backup key somewhere else too.

2. **Config.** Copy `update_config.example.json` to `update_config.json`
   (git-ignored) and fill in the repository and both public keys.

3. **Install the old version.**

   ```powershell
   .\tool\build_release.ps1 -Version 1.0.0
   .\release\1.0.0\SelfUpdateExample-Setup-1.0.0.exe
   ```

   It installs for you only, under `%LOCALAPPDATA%\Programs\SelfUpdateExample`.
   Open it: the Install line should read "silent".

4. **Release the new version** as a draft, sign it, then publish it:

   ```powershell
   .\tool\build_release.ps1 -Version 1.0.1
   gh release create v1.0.1 release\1.0.1\SelfUpdateExample-Setup-1.0.1.exe --repo <owner>/<repo> --draft --title 1.0.1 --notes "Test update."
   dart run app_self_update:sign sign-github --key release\keys\main.key --app self_update_example --repo <owner>/<repo> --tag v1.0.1 --file windows-x64=SelfUpdateExample-Setup-1.0.1.exe
   gh release edit v1.0.1 --repo <owner>/<repo> --draft=false
   ```

5. **Update.** In the installed 1.0.0, press "Check for updates". The card
   offers 1.0.1; "Update now" downloads, the app closes, and it reopens on
   1.0.1 with "Updated to 1.0.1."

## What to check

| Case | How | Expect |
|---|---|---|
| Silent update | step 5 | reopens on the new version, "Updated to …" |
| Forced update | install 1.0.0 again (step 3), add `<!-- update: {"minimumVersion": "1.0.1"} -->` to 1.0.1's notes on GitHub, check again | "Update required", no Skip |
| One copy at a time | open the app twice | the second brings the first to the front |
| A newer release without a signed file | publish 1.0.2 with only its installer, from 1.0.0 | the card offers 1.0.2 and, on "Update now", says it has no signed file and offers the browser link (it never installs the older 1.0.1) |
| Skip | "Skip this version" | no card until a newer release |
| Resume | cut the network during the download, then update again | continues from where it stopped |
| A changed file | replace the release's installer with another build (same name) without signing again | stops at `size` or `sha256`, nothing runs |
| Another key | sign with a key the app doesn't trust | stops at `signature` |
| No signed file | publish a release without `release.json` | the card offers the browser link instead |
| A copy not installed by the installer | run `build\windows\x64\runner\Release\app_self_update_example.exe` | Install reads "by hand"; "Update now" opens the downloaded installer instead of running it |
| Offline | start offline after a forced update was seen | the block still shows |
| SmartScreen or Smart App Control blocks the installer | — | the old version keeps running; the next start reports the update did not start |

GitHub allows 60 requests an hour from one address: press "Check for
updates" sparingly. GitHub also caches the release list and download links
for about a minute, so after editing a release (its notes, a replaced
file), wait a minute before checking again.

## Without clicks

For scripted runs, start the installed app with an argument:

- `--check` logs what the gate and the updater find, then quits;
- `--update-now` installs what the gate offers (the app closes and the
  installer reopens it on the new version), or quits.

Every run appends to `example-log.txt` in the app's support folder
(`%APPDATA%\Self-update example\Self-update example\`); the reopened
version's first line says whether the update landed.
