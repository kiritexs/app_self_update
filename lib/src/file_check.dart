import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;

/// Whether [file] is [size] bytes long (checked first, cheaply) and hashes
/// to [sha256] (lowercase hex).
Future<bool> fileMatches(
  File file, {
  required String sha256,
  required int size,
}) async {
  if (!await file.exists()) return false;
  if (await file.length() != size) return false;
  final digest = await crypto.sha256.bind(file.openRead()).first;
  return digest.toString() == sha256;
}
