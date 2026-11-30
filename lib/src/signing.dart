/// Signing release files: the owner's side of [Ed25519Verifier].
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart' as crypto;
import 'package:cryptography/cryptography.dart';

import 'release_manifest.dart';
import 'verifier.dart';

/// A key file protected by a passphrase was opened without one.
class PassphraseRequired implements Exception {
  /// The error.
  const PassphraseRequired();

  @override
  String toString() => 'PassphraseRequired: this key file needs a passphrase';
}

/// The passphrase doesn't open the key file (or the file was changed).
class WrongPassphrase implements Exception {
  /// The error.
  const WrongPassphrase();

  @override
  String toString() => 'WrongPassphrase: the passphrase does not open this key';
}

/// How hard a passphrase is to guess from a stolen key file: Argon2id's
/// memory, passes and lanes. [standard] is RFC 9106's second recommended
/// setting (64 MiB, 3 passes, 4 lanes), about half a second to open.
class KeyProtection {
  /// Argon2id with [memoryKiB], [iterations] and [parallelism].
  const KeyProtection({
    required this.memoryKiB,
    required this.iterations,
    required this.parallelism,
  });

  /// 64 MiB, 3 passes, 4 lanes.
  static const standard = KeyProtection(
    memoryKiB: 64 * 1024,
    iterations: 3,
    parallelism: 4,
  );

  /// Memory, in KiB.
  final int memoryKiB;

  /// Passes over the memory.
  final int iterations;

  /// Lanes.
  final int parallelism;

  /// Whether a key file may use these settings: 8 MiB to 1 GiB, 1 to 10
  /// passes, 1 to 16 lanes. Enough for any sensible setting, never so much
  /// that a crafted file could exhaust the computer opening it.
  bool get isWithinLimits =>
      memoryKiB >= 8 * 1024 &&
      memoryKiB <= 1024 * 1024 &&
      iterations >= 1 &&
      iterations <= 10 &&
      parallelism >= 1 &&
      parallelism <= 16;

  @override
  bool operator ==(Object other) =>
      other is KeyProtection &&
      other.memoryKiB == memoryKiB &&
      other.iterations == iterations &&
      other.parallelism == parallelism;

  @override
  int get hashCode => Object.hash(memoryKiB, iterations, parallelism);

  @override
  String toString() =>
      'KeyProtection(${memoryKiB ~/ 1024} MiB, $iterations passes, '
      '$parallelism lanes)';
}

/// An Ed25519 signing key.
///
/// On disk it is either its 32-byte seed in base64 (no passphrase), or,
/// protected, a small JSON file: the seed encrypted with XChaCha20-Poly1305
/// under a key derived from the passphrase with Argon2id ([KeyProtection]).
/// A wrong passphrase fails the cipher's check.
class SigningKey {
  SigningKey._(this._pair);

  final SimpleKeyPair _pair;

  static const _format = 'app_self_update.signing-key';

  /// A new random key. Store it with [export], protected by a passphrase;
  /// keep the file off any repository, with a backup off this computer.
  static Future<SigningKey> generate() async =>
      SigningKey._(await Ed25519().newKeyPair());

  /// The key whose seed is [seed] (base64, 32 bytes).
  static Future<SigningKey> fromSeed(String seed) async {
    final bytes = base64.decode(seed.trim());
    if (bytes.length != 32) {
      throw const FormatException('a signing key is a 32-byte seed');
    }
    return SigningKey._(await Ed25519().newKeyPairFromSeed(bytes));
  }

  /// The key read from the file at [path]; [passphrase] opens a protected
  /// one ([PassphraseRequired] without it, [WrongPassphrase] if it's
  /// wrong).
  static Future<SigningKey> read(String path, {String? passphrase}) async =>
      parse(await File(path).readAsString(), passphrase: passphrase);

  /// Whether [text], a key file's content, needs a passphrase.
  static bool isProtected(String text) => text.trimLeft().startsWith('{');

  /// The key in [text], a key file's content; see [read].
  static Future<SigningKey> parse(String text, {String? passphrase}) async {
    if (!isProtected(text)) return fromSeed(text);
    final _Protected file;
    try {
      file = _Protected.fromJson(jsonDecode(text));
    } on FormatException {
      rethrow;
    } on Object {
      throw const FormatException('not a signing key file');
    }
    if (passphrase == null) throw const PassphraseRequired();
    final secret = await _derive(passphrase, file.salt, file.protection);
    final List<int> seed;
    try {
      seed = await Xchacha20.poly1305Aead().decrypt(
        SecretBox(file.sealed, nonce: file.nonce, mac: Mac(file.mac)),
        secretKey: secret,
        aad: file.header,
      );
    } on SecretBoxAuthenticationError {
      throw const WrongPassphrase();
    }
    final key = await fromSeed(base64.encode(seed));
    if (await key.publicKey() != file.publicKey) {
      throw const FormatException('the key file does not match its key');
    }
    return key;
  }

  /// This key as a key file's content: protected by [passphrase] with
  /// [protection], or, without one, its seed in base64.
  Future<String> export({
    String? passphrase,
    KeyProtection protection = KeyProtection.standard,
  }) async {
    final seed = await _pair.extractPrivateKeyBytes();
    if (passphrase == null) return base64.encode(seed);
    if (!protection.isWithinLimits) {
      throw ArgumentError.value(protection, 'protection', 'out of range');
    }
    final random = Random.secure();
    List<int> bytes(int n) => [for (var i = 0; i < n; i++) random.nextInt(256)];
    final salt = bytes(16);
    final nonce = bytes(24);
    final publicKey = await this.publicKey();
    final header = _Protected.headerFor(
      publicKey: publicKey,
      protection: protection,
      salt: salt,
      nonce: nonce,
    );
    final box = await Xchacha20.poly1305Aead().encrypt(
      seed,
      secretKey: await _derive(passphrase, salt, protection),
      nonce: nonce,
      aad: header,
    );
    final json = {
      'format': _format,
      'version': 1,
      'publicKey': publicKey,
      'kdf': {
        'name': 'argon2id',
        'memoryKiB': protection.memoryKiB,
        'iterations': protection.iterations,
        'parallelism': protection.parallelism,
        'salt': base64.encode(salt),
      },
      'cipher': {'name': 'xchacha20-poly1305', 'nonce': base64.encode(nonce)},
      'sealedSeed': base64.encode([...box.cipherText, ...box.mac.bytes]),
    };
    return '${const JsonEncoder.withIndent('  ').convert(json)}\n';
  }

  static Future<SecretKey> _derive(
    String passphrase,
    List<int> salt,
    KeyProtection protection,
  ) => Argon2id(
    memory: protection.memoryKiB,
    iterations: protection.iterations,
    parallelism: protection.parallelism,
    hashLength: 32,
  ).deriveKeyFromPassword(password: passphrase, nonce: salt);

  /// Its public key, base64: what the app ships to verify with.
  Future<String> publicKey() async =>
      base64.encode((await _pair.extractPublicKey()).bytes);

  /// The signature of [message] (64 bytes).
  Future<List<int>> sign(List<int> message) async =>
      (await Ed25519().sign(message, keyPair: _pair)).bytes;
}

/// The manifest entry for [file] as [target] of [version], signed with
/// [key] over [message] (usually [appReleaseMessage]).
Future<ManifestFile> signFile({
  required SigningKey key,
  required ReleaseMessage message,
  required String target,
  required String version,
  required File file,
  String? name,
  List<Uri> mirrors = const [],
}) async {
  final size = await file.length();
  final sha256 = (await crypto.sha256.bind(file.openRead()).first).toString();
  final signature = await key.sign(
    message(target: target, version: version, sha256: sha256, size: size),
  );
  return ManifestFile(
    name: name ?? file.uri.pathSegments.last,
    sha256: sha256,
    size: size,
    signature: signature,
    mirrors: mirrors,
  );
}

/// A protected key file, read.
class _Protected {
  _Protected({
    required this.publicKey,
    required this.protection,
    required this.salt,
    required this.nonce,
    required this.sealed,
    required this.mac,
  });

  factory _Protected.fromJson(Object? json) {
    if (json is! Map ||
        json['format'] != SigningKey._format ||
        json['version'] != 1) {
      throw const FormatException('not a signing key file');
    }
    final kdf = json['kdf'] as Map;
    final cipher = json['cipher'] as Map;
    if (kdf['name'] != 'argon2id' || cipher['name'] != 'xchacha20-poly1305') {
      throw const FormatException('unknown key protection');
    }
    final protection = KeyProtection(
      memoryKiB: kdf['memoryKiB'] as int,
      iterations: kdf['iterations'] as int,
      parallelism: kdf['parallelism'] as int,
    );
    final salt = base64.decode(kdf['salt'] as String);
    final nonce = base64.decode(cipher['nonce'] as String);
    final seed = base64.decode(json['sealedSeed'] as String);
    if (!protection.isWithinLimits ||
        salt.length != 16 ||
        nonce.length != 24 ||
        seed.length != 32 + 16) {
      throw const FormatException('key file settings out of range');
    }
    return _Protected(
      publicKey: json['publicKey'] as String,
      protection: protection,
      salt: salt,
      nonce: nonce,
      sealed: seed.sublist(0, 32),
      mac: seed.sublist(32),
    );
  }

  final String publicKey;
  final KeyProtection protection;
  final List<int> salt;
  final List<int> nonce;
  final List<int> sealed;
  final List<int> mac;

  // Everything around the sealed seed is bound to it: a changed setting or
  // public key fails the check like a wrong passphrase.
  List<int> get header => headerFor(
    publicKey: publicKey,
    protection: protection,
    salt: salt,
    nonce: nonce,
  );

  static List<int> headerFor({
    required String publicKey,
    required KeyProtection protection,
    required List<int> salt,
    required List<int> nonce,
  }) => utf8.encode(
    '${SigningKey._format}:v1\n$publicKey\n'
    'argon2id:${protection.memoryKiB}:${protection.iterations}:'
    '${protection.parallelism}:${base64.encode(salt)}\n'
    'xchacha20-poly1305:${base64.encode(nonce)}',
  );
}
