/// Unpacking a release tarball (`.tar.gz`) safely: every entry is checked
/// before anything is written.
library;

import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:path/path.dart' as p;

/// Why a tarball was refused.
class TarballRefused implements Exception {
  /// Refused for [reason].
  const TarballRefused(this.reason);

  /// Why, in a few words.
  final String reason;

  @override
  String toString() => 'TarballRefused($reason)';
}

/// Sets the executable bit on [paths] (`chmod +x`).
typedef MarkExecutable = Future<void> Function(List<String> paths);

/// Unpacks the gzipped tarball [tarball] into [into], which must not exist
/// yet.
///
/// Refused ([TarballRefused]) before anything is written: absolute names,
/// `..`, hard links, a link that leads outside, an entry written through a
/// link, more than [maxEntries] entries or [maxBytes] bytes. Files the
/// tarball marks executable are made executable.
Future<void> unpackTarGz(
  File tarball,
  Directory into, {
  int maxBytes = 4 << 30,
  int maxEntries = 100000,
  MarkExecutable? markExecutable,
}) async {
  if (await into.exists()) {
    throw TarballRefused('${into.path} already exists');
  }
  final tar = File('${into.path}.tar');
  try {
    final gzIn = InputFileStream(tarball.path);
    final tarOut = OutputFileStream(tar.path);
    final bool unzipped;
    try {
      // Capped as it unzips: a gzip bomb stops here, before the disk
      // fills (each entry's header and padding take up to 1 KiB more).
      unzipped = const GZipDecoder().decodeStream(
        gzIn,
        tarOut,
        verify: true,
        maxOutputSize: maxBytes + maxEntries * 1024,
      );
    } finally {
      await tarOut.close();
      await gzIn.close();
    }
    if (!unzipped) throw const TarballRefused('not a readable .tar.gz');
    final tarIn = InputFileStream(tar.path);
    try {
      final archive = TarDecoder().decodeStream(tarIn, verify: true);
      if (archive.isEmpty) throw const TarballRefused('an empty tarball');
      final entries = checkEntries(
        archive.files,
        maxBytes: maxBytes,
        maxEntries: maxEntries,
      );
      await _write(entries, into, markExecutable ?? _chmod);
    } finally {
      await tarIn.close();
    }
  } on ArchiveException catch (e) {
    throw TarballRefused('not a readable tarball: ${e.message}');
  } on FormatException catch (e) {
    throw TarballRefused('not a readable tarball: ${e.message}');
  } finally {
    if (await tar.exists()) await tar.delete();
  }
}

/// One entry, checked: [path] is relative, normalised and inside.
class TarEntry {
  const TarEntry._(this.path, this.file, {this.link});

  /// Its path inside the tarball (`a/b/c`).
  final String path;

  /// The entry itself.
  final ArchiveFile file;

  /// A symbolic link's target (relative, inside), or null.
  final String? link;

  /// Whether it is a folder.
  bool get isDirectory => link == null && file.isDirectory;

  /// Whether the tarball marks it executable.
  bool get isExecutable => file.unixPermissions & 0x49 != 0;
}

/// Checks [files] (a tarball's entries) and returns them normalised.
/// Throws [TarballRefused] for the first entry that isn't safe.
List<TarEntry> checkEntries(
  List<ArchiveFile> files, {
  int maxBytes = 4 << 30,
  int maxEntries = 100000,
}) {
  if (files.length > maxEntries) {
    throw TarballRefused('more than $maxEntries entries');
  }
  final entries = <TarEntry>[];
  final links = <String>{};
  var bytes = 0;
  for (final file in files) {
    final path = _clean(file.name);
    if (path == null) continue; // "." or "./": the root itself
    if (file.isHardLink) throw TarballRefused('a hard link: ${file.name}');
    // Nothing may be written through a link the tarball made.
    for (
      var dir = p.posix.dirname(path);
      dir != '.';
      dir = p.posix.dirname(dir)
    ) {
      if (links.contains(dir)) {
        throw TarballRefused('written through a link: ${file.name}');
      }
    }
    String? link;
    if (file.isSymbolicLink) {
      final target = file.symbolicLink!;
      // No `..` at all: checked as text, a chain of links (`a -> ..`, then
      // `b -> a/..`) could still lead outside on disk.
      if (target.startsWith('/') ||
          target.contains('\u0000') ||
          target.split('/').contains('..')) {
        throw TarballRefused('a link outside: ${file.name}');
      }
      final resolved = p.posix.normalize(
        p.posix.join(p.posix.dirname(path), target),
      );
      if (resolved == '..' || resolved.startsWith('../')) {
        throw TarballRefused('a link outside: ${file.name}');
      }
      link = target;
      links.add(path);
    } else if (file.isFile) {
      bytes += file.size;
      if (bytes > maxBytes) throw TarballRefused('more than $maxBytes bytes');
    }
    entries.add(TarEntry._(path, file, link: link));
  }
  return entries;
}

// The entry's path made relative and normalised, null for the root; throws
// for an absolute path or one that leaves the folder.
String? _clean(String name) {
  if (name.isEmpty || name.contains('\u0000') || name.contains(r'\')) {
    throw TarballRefused('a strange name: $name');
  }
  if (name.startsWith('/')) throw TarballRefused('an absolute path: $name');
  final parts = name.split('/');
  if (parts.contains('..')) throw TarballRefused('a path with "..": $name');
  final path = p.posix.normalize(name);
  return path == '.' ? null : path;
}

Future<void> _write(
  List<TarEntry> entries,
  Directory into,
  MarkExecutable markExecutable,
) async {
  await into.create(recursive: true);
  final executables = <String>[];
  for (final entry in entries) {
    final target = p.joinAll([into.path, ...entry.path.split('/')]);
    if (entry.link != null) continue; // links last, once everything exists
    if (entry.isDirectory) {
      await Directory(target).create(recursive: true);
      continue;
    }
    await Directory(p.dirname(target)).create(recursive: true);
    final out = OutputFileStream(target);
    try {
      entry.file.writeContent(out);
    } finally {
      await out.close();
    }
    if (entry.isExecutable) executables.add(target);
  }
  for (final entry in entries.where((e) => e.link != null)) {
    final target = p.joinAll([into.path, ...entry.path.split('/')]);
    await Directory(p.dirname(target)).create(recursive: true);
    await Link(target).create(entry.link!);
  }
  if (executables.isNotEmpty) await markExecutable(executables);
}

Future<void> _chmod(List<String> paths) async {
  if (Platform.isWindows) return;
  // In batches: a command line has a limit.
  for (var i = 0; i < paths.length; i += 200) {
    final batch = paths.sublist(
      i,
      i + 200 > paths.length ? paths.length : i + 200,
    );
    final result = await Process.run('chmod', ['+x', '--', ...batch]);
    if (result.exitCode != 0) {
      throw FileSystemException('chmod failed: ${result.stderr}', batch.first);
    }
  }
}
