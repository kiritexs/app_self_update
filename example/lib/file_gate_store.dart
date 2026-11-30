import 'dart:convert';
import 'dart:io';

import 'package:remote_update_gate/remote_update_gate.dart';

/// Keeps the gate's skipped version and last manifest in a JSON file, so a
/// forced update already seen still holds offline.
class FileGateStore implements UpdateGateStore {
  FileGateStore(this._file);

  final File _file;

  Future<Map<String, dynamic>> _read() async {
    try {
      final json = jsonDecode(await _file.readAsString());
      return json is Map<String, dynamic> ? json : {};
    } catch (_) {
      return {};
    }
  }

  // Writes run one after another, so two saves at once can't lose a key.
  Future<void> _queue = Future.value();

  Future<void> _write(String key, Object value) {
    final next = _queue.then((_) async {
      final json = await _read()
        ..[key] = value;
      await _file.parent.create(recursive: true);
      final temp = File('${_file.path}.tmp');
      await temp.writeAsString(jsonEncode(json), flush: true);
      await temp.rename(_file.path);
    });
    _queue = next.catchError((Object _) {});
    return next;
  }

  @override
  Future<String?> loadSkippedVersion() async {
    final skipped = (await _read())['skipped'];
    return skipped is String ? skipped : null;
  }

  @override
  Future<void> saveSkippedVersion(String version) => _write('skipped', version);

  @override
  Future<Map<String, dynamic>?> loadCachedManifest() async {
    final manifest = (await _read())['manifest'];
    return manifest is Map<String, dynamic> ? manifest : null;
  }

  @override
  Future<void> saveCachedManifest(Map<String, dynamic> json) =>
      _write('manifest', json);
}
