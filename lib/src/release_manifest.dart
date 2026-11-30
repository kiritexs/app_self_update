/// `release.json`: a release's signed file list, one entry per target.
///
/// ```json
/// {
///   "schema": 1,
///   "files": {
///     "windows-x64": {"name": "App-Setup-1.3.0.exe", "sha256": "…",
///                     "size": 41234567, "signature": "…"}
///   }
/// }
/// ```
///
/// It carries no update policy (a forced floor, a message): that is
/// `remote_update_gate`'s, read from the release notes.
library;

import 'dart:convert';

import 'model.dart';
import 'notes.dart';

/// The `schema` this version of the package reads and writes.
const releaseManifestSchema = 1;

/// The most mirrors a file entry may list.
const maxMirrors = 3;

final _hex64 = RegExp(r'^[0-9a-f]{64}$');
final _target = RegExp(r'^[a-z0-9]+([_-][a-z0-9]+)*$');

/// Whether [target] is a full target this package reads: lowercase letters
/// and digits joined by `-` or `_` (`windows-x64`, `android-arm64-v8a`).
bool isValidTarget(String target) => _target.hasMatch(target);

// Characters no file name here may hold: path separators, Windows' `:`
// (alternate streams) and reserved `<>"|?*`, glob characters, a comma
// (Explorer reads it as a separator), and control characters.
final _badNameChar = RegExp(r'[/\\:<>"|?*\[\],\x00-\x1f]');
final _reservedName = RegExp(
  r'^(con|prn|aux|nul|com[1-9]|lpt[1-9])(\..*)?$',
  caseSensitive: false,
);

/// Whether [name] is a safe release file name: a plain name, not a path, no
/// leading dot, no characters that mean something to a shell, Windows or a
/// glob, and not a name Windows reserves (`NUL`, `CON`, …).
bool isValidFileName(String name) =>
    name.isNotEmpty &&
    name.length <= 255 &&
    !name.startsWith('.') &&
    !name.endsWith('.') &&
    !name.endsWith(' ') &&
    !_badNameChar.hasMatch(name) &&
    !_reservedName.hasMatch(name);

/// One file entry of a manifest.
class ManifestFile {
  /// An entry for the file [name].
  const ManifestFile({
    required this.name,
    required this.sha256,
    required this.size,
    this.signature,
    this.mirrors = const [],
  });

  /// The file's name, as the release's asset is named.
  final String name;

  /// Its SHA-256, 64 lowercase hex characters.
  final String sha256;

  /// Its exact size in bytes.
  final int size;

  /// Its Ed25519 signature (64 bytes), or null for an unsigned release.
  final List<int>? signature;

  /// Other https addresses of the same file.
  final List<Uri> mirrors;

  /// The entry, or null when anything in it is malformed: a half-right
  /// entry is never used.
  static ManifestFile? fromJson(Object? json) {
    if (json is! Map) return null;
    final name = json['name'];
    final sha = json['sha256'];
    final size = json['size'];
    final signature = json['signature'];
    if (name is! String || !isValidFileName(name)) return null;
    if (sha is! String || !_hex64.hasMatch(sha)) return null;
    if (size is! int || size <= 0) return null;
    List<int>? signatureBytes;
    if (signature != null) {
      if (signature is! String) return null;
      try {
        signatureBytes = base64.decode(signature);
      } on FormatException {
        return null;
      }
      if (signatureBytes.length != 64) return null;
    }
    final mirrors = <Uri>[];
    final rawMirrors = json['mirrors'];
    if (rawMirrors != null) {
      if (rawMirrors is! List) return null;
      for (final raw in rawMirrors) {
        final uri = raw is String ? Uri.tryParse(raw) : null;
        if (uri == null || uri.scheme != 'https' || uri.host.isEmpty) continue;
        if (mirrors.contains(uri)) continue;
        mirrors.add(uri);
        if (mirrors.length == maxMirrors) break;
      }
    }
    return ManifestFile(
      name: name,
      sha256: sha,
      size: size,
      signature: signatureBytes,
      mirrors: mirrors,
    );
  }

  /// The entry as JSON.
  Map<String, Object?> toJson() => {
    'name': name,
    'sha256': sha256,
    'size': size,
    if (signature != null) 'signature': base64.encode(signature!),
    if (mirrors.isNotEmpty) 'mirrors': [for (final m in mirrors) '$m'],
  };
}

/// A release's manifest.
class ReleaseManifest {
  /// A manifest with [files] by target.
  const ReleaseManifest({required this.files, this.keyId});

  /// Its file entries, by full target (`windows-x64`, …).
  final Map<String, ManifestFile> files;

  /// Which key signed it: an unsigned hint only, for trying that key
  /// first. A verifier still tries every key.
  final String? keyId;

  /// The manifest, or null when it isn't one this package can read (not an
  /// object, or a `schema` it doesn't know). Malformed file entries and
  /// targets are left out one by one.
  static ReleaseManifest? fromJson(Object? json) {
    if (json is! Map) return null;
    if (json['schema'] != releaseManifestSchema) return null;
    final files = <String, ManifestFile>{};
    final rawFiles = json['files'];
    if (rawFiles is Map) {
      for (final MapEntry(:key, :value) in rawFiles.entries) {
        if (key is! String || !isValidTarget(key)) continue;
        final file = ManifestFile.fromJson(value);
        if (file != null) files[key] = file;
      }
    }
    final keyId = json['keyId'];
    return ReleaseManifest(
      files: files,
      keyId: keyId is String && keyId.isNotEmpty ? keyId : null,
    );
  }

  /// [text] parsed as a manifest, or null.
  static ReleaseManifest? parse(String text) {
    try {
      return fromJson(jsonDecode(text));
    } on FormatException {
      return null;
    }
  }

  /// The manifest as JSON.
  Map<String, Object?> toJson() => {
    'schema': releaseManifestSchema,
    if (keyId != null) 'keyId': keyId,
    'files': {
      for (final MapEntry(:key, :value) in files.entries) key: value.toJson(),
    },
  };

  /// The release this manifest describes at [version], each file's address
  /// taken from [assets] (file name to download address). A file whose name
  /// isn't among the assets is left out. [notes] are kept as written, minus
  /// `remote_update_gate`'s hidden update marker.
  UpdateRelease toRelease({
    required String version,
    required Map<String, Uri> assets,
    Uri? page,
    String? notes,
    bool prerelease = false,
  }) {
    return UpdateRelease(
      version: version,
      page: page,
      notes: cleanNotes(notes),
      prerelease: prerelease,
      files: {
        for (final MapEntry(key: target, value: file) in files.entries)
          if (assets[file.name] case final url?)
            target: UpdateFile(
              target: target,
              name: file.name,
              url: url,
              mirrors: file.mirrors,
              sha256: file.sha256,
              size: file.size,
              signature: file.signature,
            ),
      },
    );
  }
}
