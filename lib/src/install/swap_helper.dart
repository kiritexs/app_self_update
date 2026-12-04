/// The helper that swaps an update in once the app has quit (Linux and
/// macOS): the app never replaces itself while it runs.
library;

import 'dart:io';

import 'package:path/path.dart' as p;

/// Starts a process that outlives the app, with its own environment.
typedef StartHelper =
    Future<void> Function(
      String executable,
      List<String> arguments, {
      Map<String, String>? environment,
    });

/// The swap, run by `/bin/sh` once the app has quit.
///
/// Arguments: the app's process id, the target (the app's folder, file or
/// `.app`), the staged update beside it, where the old copy goes, the log,
/// then the command that reopens the app (none: don't reopen). Every path
/// is an argument, never part of the script's text.
///
/// It waits up to 60 s for the process to end (still running: it changes
/// nothing), moves the old copy aside, moves the update in, and puts the
/// old copy back if that fails. The app reopens after a swap or a
/// put-back, so the person is never left without it.
const swapScript = r'''#!/bin/sh
# app_self_update: swaps an update in once the app has quit.
pid=$1 target=$2 staged=$3 old=$4 log=$5
shift 5
exec >>"$log" 2>&1
say() { echo "$(date '+%Y-%m-%d %H:%M:%S') $*"; }
# One swap of this target at a time.
lock="$(dirname -- "$target")/.$(basename -- "$target").swap-lock"
if ! mkdir -- "$lock" 2>/dev/null; then
  say "another swap of $target is running: nothing changed"
  exit 1
fi
trap 'rmdir -- "$lock" 2>/dev/null' EXIT
reopen() {
  if [ "$#" -gt 0 ]; then
    say "reopening"
    "$@" </dev/null >/dev/null 2>&1 &
  fi
}
say "waiting for process $pid to end"
tries=0
while kill -0 "$pid" 2>/dev/null; do
  tries=$((tries + 1))
  if [ "$tries" -ge 600 ]; then
    say "still running after 60 s: nothing changed"
    exit 1
  fi
  sleep 0.1
done
if [ -e "$old" ] || [ -L "$old" ]; then
  rm -rf -- "$old"
fi
if ! mv -- "$target" "$old"; then
  say "could not move the old copy aside: nothing changed"
  reopen "$@"
  exit 1
fi
if ! mv -- "$staged" "$target"; then
  say "could not move the update in: putting the old copy back"
  if mv -- "$old" "$target"; then
    reopen "$@"
  else
    say "putting back failed: the old copy is at $old"
  fi
  exit 1
fi
say "swapped"
reopen "$@"
exit 0
''';

/// The file names the helper uses in the updates folder.
const swapScriptName = 'swap-update.sh';

/// Its log, kept for the next start to read.
const swapLogName = 'swap-update.log';

/// The staged update beside [target] (`.<name>.new`).
String stagedPathFor(String target) =>
    p.join(p.dirname(target), '.${p.basename(target)}.new');

/// Where the old copy waits beside [target] until the new version starts
/// (`.<name>.old`).
String oldPathFor(String target) =>
    p.join(p.dirname(target), '.${p.basename(target)}.old');

/// The helper's lock beside [target] (`.<name>.swap-lock`), held while it
/// swaps.
String lockPathFor(String target) =>
    p.join(p.dirname(target), '.${p.basename(target)}.swap-lock');

// The targets this process has started a swap for: a second install of the
// same target (asked now, then again from the app's own quit) must not
// start a second helper or touch the staged copy the first one waits on.
final _swapsStarted = <String>{};

/// Whether this process has started a swap of [target].
bool swapStarted(String target) => _swapsStarted.contains(p.normalize(target));

/// Forgets a swap of [target] this process started: the version that asked
/// for it is the one running now, so nothing is still in flight. Called
/// from `confirmStarted`, where the old copy is removed.
void forgetSwap(String target) => _swapsStarted.remove(p.normalize(target));

/// Removes a lock a helper left behind when it was killed (older than two
/// minutes: a live helper holds it for seconds).
Future<void> removeStaleLock(String target, {DateTime? now}) async {
  final lock = Directory(lockPathFor(target));
  if (!await lock.exists()) return;
  final age = (now ?? DateTime.now()).difference((await lock.stat()).modified);
  if (age > const Duration(minutes: 2)) {
    try {
      await lock.delete();
    } on FileSystemException {
      // Not empty, or just taken: not ours to remove.
    }
  }
}

/// Writes [swapScript] into [folder] and starts it, detached, to swap
/// [staged] into [target] once process [pid] has ended, then run
/// [reopen] (empty: don't reopen).
Future<void> startSwap({
  required Directory folder,
  required int pid,
  required String target,
  required String staged,
  List<String> reopen = const [],
  Map<String, String>? environment,
  StartHelper? start,
}) async {
  await folder.create(recursive: true);
  final script = File(p.join(folder.path, swapScriptName));
  // Without carriage returns, whatever line endings this source file was
  // checked out with: `sh` reads a `\r` as part of each command.
  await script.writeAsString(swapScript.replaceAll('\r', ''), flush: true);
  await (start ?? _startDetached)('/bin/sh', [
    script.path,
    '$pid',
    target,
    staged,
    oldPathFor(target),
    p.join(folder.path, swapLogName),
    ...reopen,
  ], environment: environment);
  _swapsStarted.add(p.normalize(target));
}

/// Removes [path] (a file or a folder) when it is exactly the old or staged
/// copy of [target]; anything else is left alone.
Future<void> removeLeftover(String target, String path) async {
  if (path != oldPathFor(target) && path != stagedPathFor(target)) return;
  final type = await FileSystemEntity.type(path, followLinks: false);
  switch (type) {
    case FileSystemEntityType.directory:
      await Directory(path).delete(recursive: true);
    case FileSystemEntityType.notFound:
      break;
    default:
      await File(path).delete();
  }
}

Future<void> _startDetached(
  String executable,
  List<String> arguments, {
  Map<String, String>? environment,
}) => Process.start(
  executable,
  arguments,
  mode: ProcessStartMode.detached,
  environment: environment,
  includeParentEnvironment: environment == null,
);
