/// Whether a release's file entry can be trusted.
library;

import 'dart:convert';

import 'package:cryptography/cryptography.dart';

import 'model.dart';

/// The exact bytes a file entry's signature covers.
typedef ReleaseMessage =
    List<int> Function({
      required String target,
      required String version,
      required String sha256,
      required int size,
    });

final _appId = RegExp(r'^[a-z0-9]+([._-][a-z0-9]+)*$');

/// The default signed message for the app [appId]:
/// `<appId>-release:v1`, then the target, version, SHA-256 and size, one per
/// line, no newline at the end. [appId] keeps two apps' signatures apart,
/// even with the same key.
ReleaseMessage appReleaseMessage(String appId) {
  if (!_appId.hasMatch(appId)) {
    throw ArgumentError.value(
      appId,
      'appId',
      'lowercase letters and digits, joined by single . - or _',
    );
  }
  return ({
    required String target,
    required String version,
    required String sha256,
    required int size,
  }) => utf8.encode('$appId-release:v1\n$target\n$version\n$sha256\n$size');
}

/// Decides whether a release's file may be downloaded and installed.
abstract interface class ReleaseVerifier {
  /// Whether [file] of [release] is trusted.
  Future<bool> verify(UpdateRelease release, UpdateFile file);
}

/// Trusts a file entry signed with Ed25519 by any of the app's
/// [publicKeys] (base64, 32 bytes each), over the bytes [message] builds
/// from the entry's exact strings.
class Ed25519Verifier implements ReleaseVerifier {
  /// A verifier for [publicKeys]; throws when none of them is a valid
  /// Ed25519 public key, so a misconfigured app trusts nothing.
  Ed25519Verifier({required List<String> publicKeys, required this.message})
    : _keys = _decode(publicKeys) {
    if (_keys.isEmpty) {
      throw ArgumentError.value(publicKeys, 'publicKeys', 'no valid key');
    }
  }

  /// A verifier using [appReleaseMessage] for [appId].
  factory Ed25519Verifier.forApp(
    String appId, {
    required List<String> publicKeys,
  }) => Ed25519Verifier(
    publicKeys: publicKeys,
    message: appReleaseMessage(appId),
  );

  /// Builds the signed bytes for an entry.
  final ReleaseMessage message;

  final List<SimplePublicKey> _keys;

  static List<SimplePublicKey> _decode(List<String> keys) => [
    for (final key in keys)
      if (_bytes(key) case final bytes? when bytes.length == 32)
        SimplePublicKey(bytes, type: KeyPairType.ed25519),
  ];

  static List<int>? _bytes(String key) {
    try {
      return base64.decode(key.trim());
    } on FormatException {
      return null;
    }
  }

  @override
  Future<bool> verify(UpdateRelease release, UpdateFile file) async {
    final signature = file.signature;
    if (signature == null || signature.length != 64) return false;
    final signed = message(
      target: file.target,
      version: release.version,
      sha256: file.sha256,
      size: file.size,
    );
    final algorithm = Ed25519();
    for (final key in _keys) {
      final ok = await algorithm.verify(
        signed,
        signature: Signature(signature, publicKey: key),
      );
      if (ok) return true;
    }
    return false;
  }
}

/// Trusts every entry: only the size and SHA-256 are then checked, and
/// they come from the same release, so anyone who can change the release
/// can change them too. For releases that aren't signed yet; an explicit,
/// weak choice.
class HashOnlyVerifier implements ReleaseVerifier {
  /// The weak verifier.
  const HashOnlyVerifier();

  @override
  Future<bool> verify(UpdateRelease release, UpdateFile file) async => true;
}
