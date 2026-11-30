import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:app_self_update/core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

Map<String, Object?> _release(
  String tag, {
  bool draft = false,
  bool prerelease = false,
  List<String> assets = const ['App-Setup.exe', 'release.json'],
}) => {
  'tag_name': tag,
  'draft': draft,
  'prerelease': prerelease,
  'html_url': 'https://github.com/o/r/releases/tag/$tag',
  'body':
      'Notes for $tag\n\n'
      '<!-- update: {"minimumVersion": "1.0.0"} -->',
  'assets': [
    for (final name in assets)
      {
        'name': name,
        'browser_download_url':
            'https://github.com/o/r/releases/download/$tag/$name',
      },
  ],
};

String _manifest() => jsonEncode({
  'schema': 1,
  'files': {
    'windows-x64': {
      'name': 'App-Setup.exe',
      'sha256': 'c' * 64,
      'size': 42,
      'signature': base64.encode(List.filled(64, 1)),
    },
  },
});

Matcher _unread({int? status}) => throwsA(
  isA<UpdateFailure>()
      .having((e) => e.stage, 'stage', UpdateStage.check)
      .having((e) => e.httpStatus, 'httpStatus', status),
);

// A list that can't be read throws; these tests count the requests.
Future<void> _quietly(GitHubReleaseSource source) async {
  try {
    await source.list();
  } on UpdateFailure catch (e) {
    expect(e.stage, UpdateStage.check);
  }
}

class _Cache implements GitHubReleaseCache {
  final answers = <String, GitHubCachedAnswer>{};

  @override
  Future<GitHubCachedAnswer?> load(String url) async => answers[url];

  @override
  Future<void> save(String url, GitHubCachedAnswer answer) async =>
      answers[url] = answer;
}

class _BrokenCache implements GitHubReleaseCache {
  @override
  Future<GitHubCachedAnswer?> load(String url) async => null;

  @override
  Future<void> save(String url, GitHubCachedAnswer answer) async =>
      throw const FileSystemException("disk");
}

void main() {
  late List<http.Request> requests;
  late Future<http.Response> Function(http.Request) answer;

  GitHubReleaseSource source({GitHubReleaseCache? cache, int perPage = 30}) =>
      GitHubReleaseSource(
        owner: 'o',
        repo: 'r',
        perPage: perPage,
        cache: cache,
        clientFactory: () => MockClient((request) {
          requests.add(request);
          return answer(request);
        }),
      );

  setUp(() {
    requests = [];
    answer = (_) async => http.Response('[]', 200);
  });

  test(
    'lists releases with a manifest; drafts and loose tags left out',
    () async {
      answer = (request) async => http.Response(
        jsonEncode([
          _release('v1.2.0'),
          _release('v1.3.0', draft: true),
          _release('nightly'),
          _release('v1.1.0', assets: ['App-Setup.exe']),
          _release('1.0.5', prerelease: true),
        ]),
        200,
      );

      final listings = await source(perPage: 50).list();

      expect(listings.map((l) => l.version), ['1.2.0', '1.0.5']);
      expect(listings.last.prerelease, isTrue);
      expect(requests.single.url.queryParameters['per_page'], '50');
      expect(requests.single.headers['User-Agent'], isNotEmpty);
    },
  );

  test("a release's manifest becomes its files, by asset name", () async {
    answer = (request) async => request.url.host == 'api.github.com'
        ? http.Response(jsonEncode([_release('v1.2.0')]), 200)
        : http.Response(_manifest(), 200);

    final listing = (await source().list()).single;
    final release = (await listing.load())!;

    expect(release.version, '1.2.0');
    expect(release.notes, 'Notes for v1.2.0');
    final file = release.files['windows-x64']!;
    expect(
      file.url.toString(),
      'https://github.com/o/r/releases/download/v1.2.0/App-Setup.exe',
    );
    expect(file.size, 42);
  });

  test('a manifest that fails to load gives no release', () async {
    answer = (request) async => request.url.host == 'api.github.com'
        ? http.Response(jsonEncode([_release('v1.2.0')]), 200)
        : http.Response('nope', 404);

    final listing = (await source().list()).single;

    expect(await listing.load(), isNull);
  });

  test('rate limits, missing repos and errors are not "up to date"', () async {
    for (final status in [403, 404, 429, 500]) {
      answer = (_) async => http.Response('{"message":"no"}', status);
      await expectLater(
        source().list(),
        _unread(status: status),
        reason: 'HTTP $status',
      );
    }
    answer = (_) async => throw http.ClientException('offline');
    await expectLater(source().list(), _unread());
    answer = (_) async => http.Response('not json', 200);
    await expectLater(source().list(), _unread());
    // No releases at all is an answer.
    answer = (_) async => http.Response('[]', 200);
    expect(await source().list(), isEmpty);
  });

  test('the ETag is kept per address and a 304 reuses the list', () async {
    final cache = _Cache();
    answer = (_) async => http.Response(
      jsonEncode([_release('v1.2.0')]),
      200,
      headers: {'etag': '"abc"'},
    );
    expect(await source(cache: cache).list(), hasLength(1));

    answer = (request) async {
      expect(request.headers['If-None-Match'], '"abc"');
      return http.Response('', 304);
    };
    final again = await source(cache: cache).list();

    expect(again.single.version, '1.2.0');
    expect(cache.answers.keys.single, contains('per_page=30'));
  });

  test('a manifest larger than the cap is refused', () async {
    answer = (request) async => request.url.host == 'api.github.com'
        ? http.Response(jsonEncode([_release('v1.2.0')]), 200)
        : http.Response('x' * (GitHubReleaseSource.maxManifestBytes + 1), 200);

    final listing = (await source().list()).single;

    expect(await listing.load(), isNull);
  });

  test('a cache that fails to save keeps the good answer', () async {
    answer = (_) async => http.Response(
      jsonEncode([_release('v1.2.0')]),
      200,
      headers: {'etag': '"abc"'},
    );
    final logged = <String>[];
    final listings = await GitHubReleaseSource(
      owner: 'o',
      repo: 'r',
      cache: _BrokenCache(),
      log: logged.add,
      clientFactory: () => MockClient((request) => answer(request)),
    ).list();

    expect(listings.single.version, '1.2.0');
    expect(logged.single, contains('keeping the answer failed'));
  });

  test('works with findUpdate end to end', () async {
    answer = (request) async => request.url.host == 'api.github.com'
        ? http.Response(
            jsonEncode([
              _release('v1.3.0', assets: ['x']),
              _release('v1.2.0'),
            ]),
            200,
          )
        : http.Response(_manifest(), 200);

    final choice = await findUpdate(
      source(),
      targets: ['windows-x64'],
      current: '1.1.0',
    );

    expect(choice!.release.version, '1.2.0');
  });

  group('timeouts, kept answers and tag prefixes', () {
    GitHubReleaseSource with_(
      Future<http.Response> Function(http.Request) reply, {
      GitHubReleaseCache? cache,
      String? tagPrefix,
      Duration timeout = const Duration(seconds: 20),
      DateTime Function()? clock,
    }) => GitHubReleaseSource(
      owner: 'o',
      repo: 'r',
      cache: cache,
      tagPrefix: tagPrefix,
      timeout: timeout,
      clock: clock,
      clientFactory: () => MockClient((request) {
        requests.add(request);
        return reply(request);
      }),
    );

    test('a list that never comes cannot be read', () async {
      await expectLater(
        with_(
          (_) => Completer<http.Response>().future,
          timeout: const Duration(milliseconds: 50),
        ).list(),
        _unread(),
      );
    });

    test('a manifest that never comes cannot be read', () async {
      final source = with_(
        (request) => request.url.host == 'api.github.com'
            ? Future.value(http.Response(jsonEncode([_release('v1.2.0')]), 200))
            : Completer<http.Response>().future,
        timeout: const Duration(milliseconds: 50),
      );

      final listing = (await source.list()).single;

      await expectLater(listing.load(), _unread());
    });

    test('a broken answer is never kept', () async {
      final cache = _Cache();

      await expectLater(
        with_(
          (_) async => http.Response('<html>', 200, headers: {'etag': '"x"'}),
          cache: cache,
        ).list(),
        _unread(),
      );

      expect(cache.answers, isEmpty);
    });

    test('a tag prefix keeps one app of a shared repository', () async {
      final listings = await with_(
        (_) async => http.Response(
          jsonEncode([
            _release('tool-v9.0.0'),
            _release('app-v1.3.0'),
            _release('v5.0.0'),
          ]),
          200,
        ),
        tagPrefix: 'app-v',
      ).list();

      expect(listings.map((l) => l.version), ['1.3.0']);
    });

    test('after a rate limit nothing is asked until the reset', () async {
      var now = DateTime.utc(2026, 11, 30, 12);
      final reset = now.add(const Duration(minutes: 10));
      final source = with_(
        (_) async => http.Response(
          '',
          403,
          headers: {
            'x-ratelimit-remaining': '0',
            'x-ratelimit-reset': '${reset.millisecondsSinceEpoch ~/ 1000}',
          },
        ),
        clock: () => now,
      );

      await _quietly(source);
      now = now.add(const Duration(minutes: 9));
      await expectLater(
        source.list(),
        throwsA(
          isA<UpdateFailure>()
              .having((e) => e.reason, 'reason', 'rate limited')
              .having((e) => e.retryAt, 'retryAt', reset),
        ),
      );
      expect(requests, hasLength(1));

      now = now.add(const Duration(minutes: 2));
      await _quietly(source);
      expect(requests, hasLength(2));
    });
  });

  group('kept answers that do not parse, and rate limits', () {
    test('a kept answer that does not parse is not revalidated', () async {
      final cache = _Cache()
        ..answers['https://api.github.com/repos/o/r/releases?per_page=30'] =
            const GitHubCachedAnswer(etag: '"old"', body: '<html>');
      answer = (request) async {
        expect(request.headers['If-None-Match'], isNull);
        return http.Response(
          jsonEncode([_release('v1.2.0')]),
          200,
          headers: {'etag': '"new"'},
        );
      };

      final listings = await source(cache: cache).list();

      expect(listings.single.version, '1.2.0');
      expect(cache.answers.values.single.etag, '"new"');
    });

    test('a limit with no time given waits a minute', () async {
      var now = DateTime.utc(2026, 11, 30, 12);
      final source = GitHubReleaseSource(
        owner: 'o',
        repo: 'r',
        clock: () => now,
        clientFactory: () => MockClient((request) async {
          requests.add(request);
          return http.Response(
            '',
            403,
            headers: {'x-ratelimit-remaining': '9'},
          );
        }),
      );

      await _quietly(source);
      now = now.add(const Duration(seconds: 59));
      await _quietly(source);
      expect(requests, hasLength(1));
      now = now.add(const Duration(seconds: 2));
      await _quietly(source);
      expect(requests, hasLength(2));
    });

    for (final (name, headers) in [
      // The device's clock runs ahead of GitHub's.
      (
        'a reset already past',
        {'x-ratelimit-remaining': '0', 'x-ratelimit-reset': '1764500000'},
      ),
      ('a retry-after of 0', {'retry-after': '0'}),
    ]) {
      test('$name still waits a minute', () async {
        var now = DateTime.utc(2026, 11, 30, 12);
        final source = GitHubReleaseSource(
          owner: 'o',
          repo: 'r',
          clock: () => now,
          clientFactory: () => MockClient((request) async {
            requests.add(request);
            return http.Response('', 403, headers: headers);
          }),
        );

        await _quietly(source);
        now = now.add(const Duration(seconds: 59));
        await _quietly(source);
        expect(requests, hasLength(1));
        now = now.add(const Duration(seconds: 2));
        await _quietly(source);
        expect(requests, hasLength(2));
      });
    }
  });

  group('manifest server errors', () {
    test('a manifest that fails at the server is not "no release"', () async {
      answer = (request) async => request.url.host == 'api.github.com'
          ? http.Response(jsonEncode([_release('v1.2.0')]), 200)
          : http.Response('busy', 503);

      final listing = (await source().list()).single;

      await expectLater(listing.load(), _unread(status: 503));
    });
  });
}
