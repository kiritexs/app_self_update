import 'package:app_self_update/src/notes.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test("the gate's marker is removed wherever it is, over several lines", () {
    expect(
      cleanNotes(
        '## New\n- Reciters.\n\n'
        '<!--\n  update: {"minimumVersion": "1.2.0"}\n-->\nMore.',
      ),
      '## New\n- Reciters.\n\n\nMore.',
    );
  });

  test('notes without a marker stay as written, trimmed', () {
    expect(cleanNotes('  Fixes.  '), 'Fixes.');
    expect(
      cleanNotes('<!-- a normal comment -->'),
      '<!-- a normal comment -->',
    );
  });

  test('nothing left is null', () {
    expect(cleanNotes(null), isNull);
    expect(cleanNotes('<!-- update: {"message": "x"} -->'), isNull);
    expect(cleanNotes('   '), isNull);
  });
}
