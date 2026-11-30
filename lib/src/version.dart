/// Dotted versions (`1.2.0`): parsing, comparison and release tags.
library;

final RegExp _versionRe = RegExp(r'^\d+(\.\d+)*$');

/// Whether [raw] is a well-formed dotted version (`1`, `1.2`, `1.2.0`).
bool isValidVersion(String? raw) =>
    raw != null && _versionRe.hasMatch(raw.trim());

/// The numbers of a dotted version, or an empty list when it isn't one.
List<int> parseVersion(String? raw) {
  if (!isValidVersion(raw)) return const [];
  return [for (final part in raw!.trim().split('.')) int.parse(part)];
}

/// Whether version [a] is lower than [b], part by part, missing parts
/// counting as 0 (`1.2` equals `1.2.0`). False when either isn't a version.
bool versionLt(String? a, String? b) {
  final x = parseVersion(a);
  final y = parseVersion(b);
  if (x.isEmpty || y.isEmpty) return false;
  final n = x.length > y.length ? x.length : y.length;
  for (var i = 0; i < n; i++) {
    final l = i < x.length ? x[i] : 0;
    final r = i < y.length ? y[i] : 0;
    if (l != r) return l < r;
  }
  return false;
}

/// The version a release tag names: `v1.2.0` and `1.2.0` give `1.2.0`.
/// Null for a tag that isn't a dotted version (`nightly`, `1.2.0-beta`);
/// such tags are never parsed loosely.
String? versionFromTag(String? tag) {
  if (tag == null) return null;
  var t = tag.trim();
  if (t.startsWith('v') || t.startsWith('V')) t = t.substring(1);
  return isValidVersion(t) ? t : null;
}
