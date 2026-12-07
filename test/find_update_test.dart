import 'package:app_self_update/core.dart';
import 'package:flutter_test/flutter_test.dart';

UpdateFile _file(String target) => UpdateFile(
  target: target,
  name: '$target.bin',
  url: Uri.parse('https://example.com/$target.bin'),
  sha256: 'a' * 64,
  size: 10,
);

class _Source implements ReleaseSource {
  _Source(this.releases);

  /// version -> (targets, prerelease)
  final Map<String, (List<String>, bool)> releases;
  final loaded = <String>[];

  @override
  Future<List<ReleaseListing>> list() async => [
    for (final MapEntry(key: version, value: (targets, pre))
        in releases.entries)
      ReleaseListing(
        version: version,
        prerelease: pre,
        load: () async {
          loaded.add(version);
          return UpdateRelease(
            version: version,
            prerelease: pre,
            files: {for (final t in targets) t: _file(t)},
          );
        },
      ),
  ];
}

void main() {
  test('a stray tag too large to read is skipped, not a crash', () async {
    final source = _Source({
      '1.0.1': (['windows-x64'], false),
      '99999999999999999999.0': (['windows-x64'], false),
    });

    final choice = await findUpdate(
      source,
      targets: ['windows-x64'],
      current: '1.0.0',
    );

    expect(choice!.release.version, '1.0.1');
  });

  test('the newest newer release with this target is chosen', () async {
    final source = _Source({
      '1.0.0': (['windows-x64'], false),
      '1.0.2': (['linux-x64'], false),
      '1.0.1': (['windows-x64'], false),
    });

    final choice = await findUpdate(
      source,
      targets: ['windows-x64'],
      current: '1.0.0',
    );

    // A Linux-only 1.0.2 doesn't hide the Windows 1.0.1.
    expect(choice!.release.version, '1.0.1');
    expect(choice.file.target, 'windows-x64');
    expect(source.loaded, ['1.0.2', '1.0.1']);
  });

  test('targets are tried in the app order of preference', () async {
    final source = _Source({
      '2.0.0': (['windows-x64', 'windows-arm64'], false),
    });

    final choice = await findUpdate(
      source,
      targets: ['windows-arm64', 'windows-x64'],
      current: '1.0.0',
    );

    expect(choice!.file.target, 'windows-arm64');
  });

  test('nothing when up to date, or the running version is unknown', () async {
    final source = _Source({
      '1.0.0': (['windows-x64'], false),
    });

    expect(
      await findUpdate(source, targets: ['windows-x64'], current: '1.0.0'),
      isNull,
    );
    expect(
      await findUpdate(source, targets: ['windows-x64'], current: null),
      isNull,
    );
    expect(
      await findUpdate(source, targets: ['windows-x64'], current: 'dev'),
      isNull,
    );
  });

  test('a skipped version and pre-releases are passed over', () async {
    final source = _Source({
      '1.2.0': (['windows-x64'], true),
      '1.1.0': (['windows-x64'], false),
      '1.0.1': (['windows-x64'], false),
    });

    final choice = await findUpdate(
      source,
      targets: ['windows-x64'],
      current: '1.0.0',
      skipped: '1.1.0',
    );
    expect(choice!.release.version, '1.0.1');

    final withPre = await findUpdate(
      source,
      targets: ['windows-x64'],
      current: '1.0.0',
      includePrereleases: true,
    );
    expect(withPre!.release.version, '1.2.0');
  });

  test("the app's eligible rule decides too (a staged rollout)", () async {
    final source = _Source({
      '1.2.0': (['windows-x64'], false),
      '1.1.0': (['windows-x64'], false),
    });

    final choice = await findUpdate(
      source,
      targets: ['windows-x64'],
      current: '1.0.0',
      eligible: (r) => r.version != '1.2.0',
    );

    expect(choice!.release.version, '1.1.0');
  });

  test('no more than maxLoads manifests are read', () async {
    final source = _Source({
      for (var i = 1; i <= 9; i++) '1.$i.0': (['linux-x64'], false),
    });

    final choice = await findUpdate(
      source,
      targets: ['windows-x64'],
      current: '1.0.0',
      maxLoads: 3,
    );

    expect(choice, isNull);
    expect(source.loaded, hasLength(3));
  });

  test('a newer release whose manifest could not be fetched throws', () async {
    final source = _Offline();

    await expectLater(
      findUpdate(source, targets: ['windows-x64'], current: '1.0.0'),
      throwsA(
        isA<UpdateFailure>().having((e) => e.stage, 'stage', UpdateStage.check),
      ),
    );
    // Up to date: the unreadable one is not newer, nothing to report.
    expect(
      await findUpdate(source, targets: ['windows-x64'], current: '2.0.0'),
      isNull,
    );
  });

  test('a release accept passes over makes way for an older one', () async {
    final source = _Source({
      '1.3.0': (['windows-x64'], false),
      '1.2.0': (['windows-x64'], false),
    });
    final asked = <String>[];

    final choice = await findUpdate(
      source,
      targets: ['windows-x64'],
      current: '1.0.0',
      accept: (c) async {
        asked.add(c.release.version);
        return c.release.version != '1.3.0';
      },
    );

    expect(choice!.release.version, '1.2.0');
    expect(asked, ['1.3.0', '1.2.0']);
  });

  test('nothing accepted is nothing offered', () async {
    final choice = await findUpdate(
      _Source({
        '1.3.0': (['windows-x64'], false),
      }),
      targets: ['windows-x64'],
      current: '1.0.0',
      accept: (_) async => false,
    );

    expect(choice, isNull);
  });
}

class _Offline implements ReleaseSource {
  @override
  Future<List<ReleaseListing>> list() async => [
    // An older release that reads fine is not offered in its place.
    ReleaseListing(
      version: '1.0.5',
      load: () async =>
          UpdateRelease(version: '1.0.5', files: {'windows-x64': _file('w')}),
    ),
    ReleaseListing(
      version: '1.1.0',
      load: () async => throw const UpdateFailure(
        UpdateStage.check,
        'its manifest could not be reached',
      ),
    ),
  ];
}
