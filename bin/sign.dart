// The owner's signing tool, meant for the owner's own computer:
// the private key must not leave it.
//
//   dart run app_self_update:sign new-key --key <path> [--no-passphrase]
//   dart run app_self_update:sign passphrase --key <path> [--no-passphrase]
//   dart run app_self_update:sign public-key --key <path>
//   dart run app_self_update:sign sign --key <path> --app <id>
//       --version <v> --manifest release.json
//       --file windows-x64=build/App-Setup-1.3.0.exe [--file …]
//       [--key-id <id>] [--merge]
//   dart run app_self_update:sign sign-github --key <path> --app <id>
//       --repo <owner/repo> --tag v1.3.0
//       --file windows-x64=App-Setup-1.3.0.exe [--file …] [--key-id <id>]
//       [--tag-prefix app-v]
//
// `sign-github` signs a draft release's assets (downloaded with the GitHub
// CLI, `gh`) and uploads its `release.json`; it refuses a published release.
//
// A new key is protected by a passphrase, asked for without echo; for CI,
// set APP_SELF_UPDATE_KEY_PASSPHRASE instead (and, for `passphrase`, the
// new one in APP_SELF_UPDATE_NEW_KEY_PASSPHRASE). It never falls back to no
// passphrase on its own: --no-passphrase says so.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:app_self_update/core.dart';
import 'package:app_self_update/src/version.dart';

Future<void> main(List<String> args) async {
  if (args.isEmpty) return _usage();
  final options = _Options.parse(args.skip(1).toList());
  if (options == null) return _usage();
  try {
    switch (args.first) {
      case 'new-key':
        await _newKey(options);
      case 'passphrase':
        await _changePassphrase(options);
      case 'public-key':
        await _publicKey(options);
      case 'sign':
        await _sign(options);
      case 'sign-github':
        await _signGitHub(options);
      default:
        _usage();
    }
  } on _Stop catch (stop) {
    stderr.writeln(stop.message);
    exitCode = 1;
  } finally {
    // A prompt left stdin listened to, which would keep the tool running.
    await _lines?.cancel();
  }
}

Future<void> _newKey(_Options o) async {
  final path = o.required('key');
  final file = File(path);
  if (await file.exists()) {
    throw _Stop('$path exists: a key is never overwritten.');
  }
  final passphrase = o.flags.contains('no-passphrase')
      ? null
      : await _newPassphrase('New passphrase for $path', _passphraseVariable);
  final key = await SigningKey.generate();
  final content = await key.export(passphrase: passphrase);
  await file.parent.create(recursive: true);
  try {
    // Created only if it isn't there: an existing key is never overwritten,
    // even by two runs at once.
    await file.create(exclusive: true);
  } on FileSystemException {
    throw _Stop('$path exists: a key is never overwritten.');
  }
  await _ownerOnly(file);
  await file.writeAsString(content, flush: true);
  stdout
    ..writeln(
      'Private key written to $path'
      '${passphrase == null ? ' WITHOUT a passphrase' : ''}. Keep it off any',
    )
    ..writeln('repository and CI, and copy a backup off this computer.')
    ..writeln('Public key (ship it in the app):')
    ..writeln(await key.publicKey());
}

Future<void> _changePassphrase(_Options o) async {
  final path = o.required('key');
  final key = await _readKey(path, warnPlain: false);
  // The new one never comes from the variable that opened the key: that
  // would set the same passphrase again.
  final passphrase = o.flags.contains('no-passphrase')
      ? null
      : await _newPassphrase(
          'New passphrase for $path',
          _newPassphraseVariable,
        );
  final content = await key.export(passphrase: passphrase);
  // Written beside, readable by its owner only before a byte goes in, then
  // moved over: a crash never leaves half a key, and a failure no copy.
  final temp = File('$path.new');
  try {
    await temp.create(exclusive: true);
  } on FileSystemException {
    throw _Stop('${temp.path} exists: remove it, then try again.');
  }
  try {
    await _ownerOnly(temp);
    await temp.writeAsString(content, flush: true);
    await temp.rename(path);
  } catch (_) {
    try {
      await temp.delete();
    } catch (_) {}
    rethrow;
  }
  stdout.writeln(
    passphrase == null
        ? 'The passphrase is removed from $path.'
        : 'The passphrase of $path is set. Update any backup copy too.',
  );
}

/// On Linux and macOS, [file] readable by its owner only.
Future<void> _ownerOnly(File file) async {
  if (!Platform.isWindows) await Process.run('chmod', ['600', file.path]);
}

Future<void> _publicKey(_Options o) async {
  final key = await _readKey(o.required('key'));
  stdout.writeln(await key.publicKey());
}

Future<void> _sign(_Options o) async {
  final key = await _readKey(o.required('key'));
  final message = _message(o.required('app'));
  final version = _version(o.required('version'));
  final manifestPath = o.required('manifest');
  final files = _targets(o.files);
  final manifestFile = File(manifestPath);
  // A release.json records no version, so one left from an earlier release
  // would keep entries signed for that version: it starts fresh unless
  // --merge asks to add to it (several files of the same release).
  final merge = o.flags.contains('merge');
  final existing = merge && await manifestFile.exists()
      ? ReleaseManifest.parse(await manifestFile.readAsString())
      : null;
  final entries = {...?existing?.files};
  for (final MapEntry(key: target, value: path) in files.entries) {
    final file = File(path);
    if (!await file.exists()) throw _Stop('No file at $path.');
    final name = file.uri.pathSegments.last;
    if (!isValidFileName(name)) {
      throw _Stop('$name: a release file name must be a plain, safe name.');
    }
    entries[target] = await signFile(
      key: key,
      message: message,
      target: target,
      version: version,
      file: file,
    );
    stdout.writeln('Signed $target: ${entries[target]!.name}');
  }
  await _write(manifestFile, entries, o, existing);
  stdout.writeln('Wrote $manifestPath.');
}

Future<void> _signGitHub(_Options o) async {
  final key = await _readKey(o.required('key'));
  final message = _message(o.required('app'));
  final repo = o.required('repo');
  final tag = o.required('tag');
  // With --tag-prefix (a repository releasing several apps), the same rule
  // as the apps' GitHubReleaseSource(tagPrefix:).
  final prefix = o.values['tag-prefix'];
  final unprefixed = prefix == null
      ? tag
      : tag.startsWith(prefix)
      ? tag.substring(prefix.length)
      : throw _Stop('$tag does not start with --tag-prefix $prefix.');
  final version = versionFromTag(unprefixed);
  if (version == null) throw _Stop('$tag is not a dotted version tag.');
  final assets = _targets(o.files);

  final view = await _gh([
    'release', 'view', tag, '--repo', repo, '--json', 'isDraft,assets', //
  ]);
  final json = jsonDecode(view) as Map<String, Object?>;
  if (json['isDraft'] != true) {
    throw _Stop('$tag is published: only a draft release is signed.');
  }
  final names = {
    for (final a in (json['assets'] as List? ?? const []))
      if (a is Map && a['name'] is String) a['name'] as String,
  };
  final temp = await Directory.systemTemp.createTemp('app_self_update-');
  try {
    final entries = <String, ManifestFile>{};
    for (final MapEntry(key: target, value: name) in assets.entries) {
      if (!isValidFileName(name)) {
        throw _Stop('$name: a release file name must be a plain, safe name.');
      }
      if (!names.contains(name)) throw _Stop('$tag has no asset $name.');
      await _gh([
        'release', 'download', tag, '--repo', repo, //
        '--pattern', name, '--dir', temp.path, '--clobber',
      ]);
      entries[target] = await signFile(
        key: key,
        message: message,
        target: target,
        version: version,
        file: File('${temp.path}${Platform.pathSeparator}$name'),
        name: name,
      );
      stdout.writeln('Signed $target: $name');
    }
    final manifest = File('${temp.path}${Platform.pathSeparator}release.json');
    await _write(manifest, entries, o, null);
    // Published meanwhile? Then it isn't signed after the fact.
    final again = jsonDecode(
      await _gh(['release', 'view', tag, '--repo', repo, '--json', 'isDraft']),
    );
    if (again is! Map || again['isDraft'] != true) {
      throw _Stop('$tag was published meanwhile: nothing uploaded.');
    }
    await _gh([
      'release', 'upload', tag, manifest.path, '--repo', repo, '--clobber', //
    ]);
    stdout.writeln('Uploaded release.json to the draft $tag of $repo.');
  } finally {
    await temp.delete(recursive: true);
  }
}

Future<void> _write(
  File file,
  Map<String, ManifestFile> entries,
  _Options o,
  ReleaseManifest? existing,
) async {
  final manifest = ReleaseManifest(
    files: entries,
    keyId: o.values['key-id'] ?? existing?.keyId,
  );
  await file.writeAsString(
    '${const JsonEncoder.withIndent('  ').convert(manifest.toJson())}\n',
    flush: true,
  );
}

Future<SigningKey> _readKey(String path, {bool warnPlain = true}) async {
  final file = File(path);
  if (!await file.exists()) {
    throw _Stop('No key at $path: run new-key first.');
  }
  final text = await file.readAsString();
  try {
    if (!SigningKey.isProtected(text)) {
      if (warnPlain) {
        stderr.writeln(
          'Warning: $path has no passphrase. Add one with:\n'
          '  dart run app_self_update:sign passphrase --key $path',
        );
      }
      return await SigningKey.parse(text);
    }
    return await SigningKey.parse(
      text,
      passphrase: await _passphrase('Passphrase for $path'),
    );
  } on WrongPassphrase {
    throw _Stop('Wrong passphrase for $path.');
  } on FormatException catch (e) {
    throw _Stop('$path is not a signing key: ${e.message}');
  }
}

/// Where CI gives the passphrase that opens a key (and a new key's).
const _passphraseVariable = 'APP_SELF_UPDATE_KEY_PASSPHRASE';

/// Where CI gives the new passphrase for `passphrase`.
const _newPassphraseVariable = 'APP_SELF_UPDATE_NEW_KEY_PASSPHRASE';

/// The passphrase that opens a key: from [_passphraseVariable] when set,
/// else asked for in the terminal without echo. Never assumed.
Future<String> _passphrase(String prompt) async {
  final fromEnvironment = Platform.environment[_passphraseVariable];
  if (fromEnvironment != null && fromEnvironment.isNotEmpty) {
    return fromEnvironment;
  }
  _needTerminal(_passphraseVariable);
  return _ask('$prompt: ');
}

/// A passphrase being set: from [variable] when set, else asked for twice
/// in the terminal. At least 8 characters, printable ASCII only: a Windows
/// console and an environment variable encode other letters differently,
/// so a passphrase set one way wouldn't open the key the other way.
Future<String> _newPassphrase(String prompt, String variable) async {
  final fromEnvironment = Platform.environment[variable];
  final String passphrase;
  if (fromEnvironment != null && fromEnvironment.isNotEmpty) {
    passphrase = fromEnvironment;
  } else {
    _needTerminal(variable);
    passphrase = await _ask('$prompt: ');
    if (passphrase.length >= 8 && await _ask('Again: ') != passphrase) {
      throw const _Stop('The passphrases differ.');
    }
  }
  if (passphrase.length < 8) {
    throw const _Stop(
      'A passphrase has 8 characters at least; longer is better.',
    );
  }
  if (!RegExp(r'^[\x20-\x7E]+$').hasMatch(passphrase)) {
    throw const _Stop(
      'Use letters, digits, spaces and symbols from the English keyboard '
      'only: other letters reach the tool differently from a console and '
      'from an environment variable.',
    );
  }
  return passphrase;
}

void _needTerminal(String variable) {
  if (!stdin.hasTerminal) {
    throw _Stop(
      'A passphrase is needed: run this in a terminal, or set $variable.',
    );
  }
}

StreamIterator<String>? _lines;

/// A line typed without echo. Read asynchronously, so Ctrl+C can still
/// turn echo back on before the tool stops.
Future<String> _ask(String prompt) async {
  stderr.write(prompt);
  // Windows turns echo off only in line mode.
  stdin.lineMode = true;
  stdin.echoMode = false;
  final interrupt = ProcessSignal.sigint.watch().listen((_) {
    stdin.echoMode = true;
    stderr.writeln();
    exit(130);
  });
  try {
    final lines = _lines ??= StreamIterator(
      stdin.transform(systemEncoding.decoder).transform(const LineSplitter()),
    );
    return await lines.moveNext() ? lines.current : '';
  } finally {
    await interrupt.cancel();
    stdin.echoMode = true;
    stderr.writeln();
  }
}

ReleaseMessage _message(String appId) {
  try {
    return appReleaseMessage(appId);
  } on ArgumentError {
    throw _Stop(
      '--app $appId: lowercase letters and digits, joined by single dots, '
      'dashes or underscores.',
    );
  }
}

String _version(String raw) {
  if (!isValidVersion(raw)) throw _Stop('--version $raw is not a version.');
  return raw.trim();
}

Map<String, String> _targets(List<String> raw) {
  if (raw.isEmpty) throw const _Stop('Name at least one --file target=value.');
  final targets = <String, String>{};
  for (final pair in raw) {
    final at = pair.indexOf('=');
    if (at <= 0 || at == pair.length - 1) {
      throw _Stop('--file $pair: write it as target=value.');
    }
    final target = pair.substring(0, at);
    // The same rule the reader uses: a target it would drop is refused here.
    if (!isValidTarget(target)) {
      throw _Stop(
        '--file $pair: the target is lowercase letters and digits joined '
        'by - or _ (windows-x64, macos-universal, linux-x64).',
      );
    }
    targets[target] = pair.substring(at + 1);
  }
  return targets;
}

Future<String> _gh(List<String> args) async {
  final ProcessResult result;
  try {
    result = await Process.run('gh', args);
  } on ProcessException {
    throw const _Stop('The GitHub CLI (gh) is needed: https://cli.github.com');
  }
  if (result.exitCode != 0) {
    throw _Stop('gh ${args.take(2).join(' ')} failed: ${result.stderr}');
  }
  return result.stdout as String;
}

void _usage() {
  stderr.writeln(
    'Usage:\n'
    '  dart run app_self_update:sign new-key --key <path> [--no-passphrase]\n'
    '  dart run app_self_update:sign passphrase --key <path> '
    '[--no-passphrase]\n'
    '  dart run app_self_update:sign public-key --key <path>\n'
    '  dart run app_self_update:sign sign --key <path> --app <id> '
    '--version <v> --manifest <release.json> --file <target>=<path> ...\n'
    '  dart run app_self_update:sign sign-github --key <path> --app <id> '
    '--repo <owner/repo> --tag <tag> --file <target>=<asset name> ...\n'
    'Options: --key-id <id> (sign, sign-github); --tag-prefix <p> '
    '(sign-github: tags like app-v1.3.0); --merge (sign: add to an '
    'existing release.json of the same release instead of starting fresh)\n'
    'A passphrase is asked for without echo, or read from '
    '$_passphraseVariable (CI).',
  );
  exitCode = 64;
}

class _Stop implements Exception {
  const _Stop(this.message);
  final String message;
}

class _Options {
  _Options(this.values, this.files, this.flags);

  final Map<String, String> values;
  final List<String> files;
  final Set<String> flags;

  /// Options that take no value.
  static const _flagNames = {'merge', 'no-passphrase'};

  static _Options? parse(List<String> args) {
    final values = <String, String>{};
    final files = <String>[];
    final flags = <String>{};
    for (var i = 0; i < args.length; i++) {
      final arg = args[i];
      if (!arg.startsWith('--')) return null;
      final name = arg.substring(2);
      if (_flagNames.contains(name)) {
        flags.add(name);
        continue;
      }
      if (i + 1 == args.length) return null;
      final value = args[++i];
      if (name == 'file') {
        files.add(value);
      } else {
        values[name] = value;
      }
    }
    return _Options(values, files, flags);
  }

  String required(String name) =>
      values[name] ?? (throw _Stop('--$name is needed.'));
}
