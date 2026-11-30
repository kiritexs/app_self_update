/// Release notes as a person reads them.
library;

// The update policy `remote_update_gate` reads from release notes, a hidden
// comment like `<!-- update: {"minimumVersion": "1.2.0"} -->`. This package
// doesn't read the policy (forced updates are the gate's); it only removes
// the comment, so notes shown as plain text never show it.
final _marker = RegExp(r'<!--\s*update:\s*\{[\s\S]*?\}\s*-->');

/// [notes] without the gate's update marker, trimmed; null when nothing is
/// left.
String? cleanNotes(String? notes) {
  if (notes == null) return null;
  final text = notes.replaceAll(_marker, '').trim();
  return text.isEmpty ? null : text;
}
