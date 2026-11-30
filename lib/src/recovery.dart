/// Did an install land? A note written before handing over, read at the
/// next start.
library;

import 'dart:convert';
import 'dart:io';

import 'version.dart';

/// An install handed to the installer and not yet seen to land.
class PendingInstall {
  /// A pending install of [version] for [target].
  const PendingInstall({
    required this.version,
    required this.target,
    required this.attempts,
    required this.at,
    this.reported = false,
    this.fileName,
  });

  /// The version being installed.
  final String version;

  /// The target its file was for.
  final String target;

  /// How many times this version was handed to the installer.
  final int attempts;

  /// When it was last handed over.
  final DateTime at;

  /// Whether a failure was already reported at a start (so it is reported
  /// once, not at every start).
  final bool reported;

  /// The downloaded file's name in the updates folder, removed once the
  /// install has landed; null in a note from before it was kept.
  final String? fileName;

  /// A copy with the fields given.
  PendingInstall copyWith({int? attempts, DateTime? at, bool? reported}) =>
      PendingInstall(
        version: version,
        target: target,
        attempts: attempts ?? this.attempts,
        at: at ?? this.at,
        reported: reported ?? this.reported,
        fileName: fileName,
      );

  /// As JSON.
  Map<String, Object?> toJson() => {
    'version': version,
    'target': target,
    'attempts': attempts,
    'at': at.toUtc().toIso8601String(),
    'reported': reported,
    if (fileName != null) 'fileName': fileName,
  };

  /// From JSON, or null when anything is missing or malformed.
  static PendingInstall? fromJson(Object? json) {
    if (json is! Map) return null;
    final version = json['version'];
    final target = json['target'];
    final attempts = json['attempts'];
    final at = json['at'] is String ? DateTime.tryParse(json['at']) : null;
    if (version is! String || !isValidVersion(version)) return null;
    if (target is! String || attempts is! int || attempts < 1 || at == null) {
      return null;
    }
    return PendingInstall(
      version: version,
      target: target,
      attempts: attempts,
      at: at,
      reported: json['reported'] == true,
      fileName: json['fileName'] is String ? json['fileName'] as String : null,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is PendingInstall &&
      other.version == version &&
      other.target == target &&
      other.attempts == attempts &&
      other.at == at &&
      other.reported == reported &&
      other.fileName == fileName;

  @override
  int get hashCode =>
      Object.hash(version, target, attempts, at, reported, fileName);

  // Written out: an obfuscated build would print the class's short name.
  @override
  String toString() =>
      'PendingInstall($version, $target, attempt $attempts, '
      '${at.toIso8601String()}${reported ? ', reported' : ''}'
      '${fileName == null ? '' : ', $fileName'})';
}

/// Keeps the [PendingInstall] across a restart; the app may back it with
/// its own storage. [FileRecoveryStore] is the default.
abstract interface class UpdateRecoveryStore {
  /// The pending install, or null.
  Future<PendingInstall?> load();

  /// Keeps [pending].
  Future<void> save(PendingInstall pending);

  /// Forgets it.
  Future<void> clear();
}

/// [UpdateRecoveryStore] in a small JSON file, written to a temporary file
/// first and then renamed, so a crash never leaves half a file. A file that
/// can't be read counts as none.
class FileRecoveryStore implements UpdateRecoveryStore {
  /// A store in [file].
  FileRecoveryStore(this.file);

  /// Where it is kept.
  final File file;

  @override
  Future<PendingInstall?> load() async {
    try {
      if (!await file.exists()) return null;
      return PendingInstall.fromJson(jsonDecode(await file.readAsString()));
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> save(PendingInstall pending) async {
    await file.parent.create(recursive: true);
    final temp = File('${file.path}.tmp');
    await temp.writeAsString(jsonEncode(pending.toJson()), flush: true);
    await temp.rename(file.path);
  }

  @override
  Future<void> clear() async {
    for (final f in [file, File('${file.path}.tmp')]) {
      try {
        if (await f.exists()) await f.delete();
      } catch (_) {}
    }
  }
}

/// What the start found about the last install.
sealed class StartCheck {
  const StartCheck();
}

/// Nothing was pending (or a failure was already reported).
final class StartNothing extends StartCheck {
  /// Nothing.
  const StartNothing();

  @override
  String toString() => 'StartNothing()';
}

/// The pending install landed: the app runs [version].
final class StartInstalled extends StartCheck {
  /// Installed, running [version].
  const StartInstalled(this.version);

  /// The version now running.
  final String version;

  @override
  String toString() => 'StartInstalled($version)';
}

/// The pending install didn't land: the app still runs its old version
/// (the installer was blocked, cancelled or failed). After two attempts an
/// app should offer to install by hand.
final class StartFailed extends StartCheck {
  /// Failed, with the [pending] install and its attempts.
  const StartFailed(this.pending);

  /// The install that didn't land.
  final PendingInstall pending;

  @override
  String toString() => 'StartFailed($pending)';
}

/// Compares what [store] holds with [currentVersion] at a start.
///
/// Running the pending version or newer: [StartInstalled], and the store is
/// cleared. Still older: [StartFailed] once (marked reported), then
/// [StartNothing] until the next install. An unreadable [currentVersion]
/// tells nothing.
Future<StartCheck> checkAfterStart(
  UpdateRecoveryStore store, {
  required String currentVersion,
}) async {
  final pending = await store.load();
  if (pending == null || !isValidVersion(currentVersion)) {
    return const StartNothing();
  }
  if (!versionLt(currentVersion, pending.version)) {
    await store.clear();
    return StartInstalled(currentVersion.trim());
  }
  if (pending.reported) return const StartNothing();
  final reported = pending.copyWith(reported: true);
  await store.save(reported);
  return StartFailed(reported);
}

/// Saves the pending install of [version] for [target] before handing it
/// over, counting the attempts for the same version.
Future<PendingInstall> recordInstall(
  UpdateRecoveryStore store, {
  required String version,
  required String target,
  String? fileName,
  DateTime? now,
}) async {
  final previous = await store.load();
  final attempts = previous != null && previous.version == version
      ? previous.attempts + 1
      : 1;
  final pending = PendingInstall(
    version: version,
    target: target,
    attempts: attempts,
    at: now ?? DateTime.now(),
    fileName: fileName,
  );
  await store.save(pending);
  return pending;
}
