import 'package:app_self_update/src/version.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('dotted versions compare part by part', () {
    expect(versionLt('1.2.0', '1.10.0'), isTrue);
    expect(versionLt('1.2', '1.2.0'), isFalse);
    expect(versionLt('1.2.0', '1.2'), isFalse);
    expect(versionLt('2.0.0', '1.9.9'), isFalse);
  });

  test('an invalid version is never lower or higher', () {
    expect(versionLt('', '1.0.0'), isFalse);
    expect(versionLt('1.0.0', 'beta'), isFalse);
    expect(isValidVersion('1.2.0-beta'), isFalse);
  });

  test('a part too large for an integer is not a version, not a crash', () {
    const huge = '99999999999999999999.0';
    expect(isValidVersion(huge), isFalse);
    expect(parseVersion(huge), isEmpty);
    expect(versionLt('1.0.0', huge), isFalse);
    expect(versionFromTag('v$huge'), isNull);
    expect(isValidVersion('9223372036854775807.1'), isTrue);
  });

  test('tags: a leading v is dropped, anything else must be a version', () {
    expect(versionFromTag('v1.3.0'), '1.3.0');
    expect(versionFromTag('1.3.0'), '1.3.0');
    expect(versionFromTag('V2'), '2');
    expect(versionFromTag('nightly'), isNull);
    expect(versionFromTag('v1.3.0-rc1'), isNull);
    expect(versionFromTag(null), isNull);
  });
}
