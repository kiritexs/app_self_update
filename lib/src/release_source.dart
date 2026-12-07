/// Where releases come from, and how one is picked for this app.
library;

import 'failure.dart';
import 'model.dart';
import 'version.dart';

/// A release as a source lists it, before its manifest is read.
class ReleaseListing {
  /// A listing for [version]; [load] reads its manifest.
  const ReleaseListing({
    required this.version,
    required this.load,
    this.prerelease = false,
  });

  /// Its dotted version.
  final String version;

  /// Whether it is a pre-release.
  final bool prerelease;

  /// Reads the release with its files, or null when it has no manifest this
  /// package can read. Throws [UpdateFailure] at [UpdateStage.check] when
  /// the manifest couldn't be fetched (offline). Called only for a release
  /// that could be offered.
  final Future<UpdateRelease?> Function() load;
}

/// A source of releases: GitHub, a JSON feed, an app's own server.
abstract interface class ReleaseSource {
  /// Recent releases; an empty list when there are none. Throws
  /// [UpdateFailure] at [UpdateStage.check] when they can't be read
  /// (offline, rate limited, an error), so an app can tell "up to date" from
  /// "couldn't look".
  Future<List<ReleaseListing>> list();
}

/// The release and file an app should update to.
class UpdateChoice {
  /// [file] of [release].
  const UpdateChoice(this.release, this.file);

  /// The release.
  final UpdateRelease release;

  /// Its file for this app's target.
  final UpdateFile file;
}

/// The newest release newer than [current] that has a file for one of
/// [targets] (in the app's order of preference), or null.
///
/// Releases are picked per target across the listing, not only the newest:
/// an app may publish a release for some systems only, and reading only the
/// latest would hide an older release that has this system's file.
///
/// - Null when [current] isn't a valid version: nothing is newer than an
///   unknown version.
/// - [skipped] (the person's "skip this version") is never offered.
/// - Pre-releases only with [includePrereleases].
/// - [eligible] is the app's own rule (a staged rollout, say).
/// - [accept] is asked about each release that has a file for this app,
///   newest first: false passes it over, as if it weren't there (the facade
///   checks the signature here, so a release nobody could install is never
///   offered).
/// - At most [maxLoads] manifests are read, newest first; one this package
///   can't read is passed over.
/// - Throws [UpdateFailure] at [UpdateStage.check] when the list couldn't
///   be read, or when a newer release's manifest couldn't be fetched
///   (offline mid-way): an older release is never offered in its place.
Future<UpdateChoice?> findUpdate(
  ReleaseSource source, {
  required List<String> targets,
  required String? current,
  String? skipped,
  bool includePrereleases = false,
  bool Function(UpdateRelease release)? eligible,
  Future<bool> Function(UpdateChoice choice)? accept,
  int maxLoads = 5,
}) async {
  if (!isValidVersion(current) || targets.isEmpty) return null;
  final listings = [...await source.list()]
    ..retainWhere((l) => isValidVersion(l.version))
    ..sort((a, b) => _newestFirst(a.version, b.version));
  var loads = 0;
  for (final listing in listings) {
    if (!versionLt(current, listing.version)) break;
    if (listing.version == skipped) continue;
    if (listing.prerelease && !includePrereleases) continue;
    if (loads++ == maxLoads) break;
    final UpdateRelease? release;
    try {
      release = await listing.load();
    } on UpdateFailure catch (e) {
      // Offline mid-way: this newer release may be the one to offer, so
      // neither "up to date" nor an older one.
      if (e.stage == UpdateStage.check) rethrow;
      continue;
    } catch (_) {
      continue;
    }
    if (release == null) continue;
    if (eligible != null && !eligible(release)) continue;
    final file = release.fileFor(targets);
    if (file == null) continue;
    final choice = UpdateChoice(release, file);
    if (accept != null && !await accept(choice)) continue;
    return choice;
  }
  return null;
}

int _newestFirst(String a, String b) {
  if (versionLt(a, b)) return 1;
  if (versionLt(b, a)) return -1;
  return 0;
}
