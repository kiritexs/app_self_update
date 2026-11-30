/// Releases from GitHub, each with a `release.json` asset.
library;

import 'dart:convert';

import 'package:http/http.dart' as http;

import 'failure.dart';
import 'model.dart';
import 'release_manifest.dart';
import 'release_source.dart';
import 'version.dart';

/// A cached answer of GitHub's release list.
class GitHubCachedAnswer {
  /// An answer with its [etag] and [body].
  const GitHubCachedAnswer({required this.etag, required this.body});

  /// The `ETag` GitHub sent with it.
  final String etag;

  /// The list, as GitHub sent it.
  final String body;
}

/// Keeps the last release list per request address, so an unchanged list
/// isn't sent again. Without a token it saves bandwidth, not quota: GitHub
/// counts a `304` against the limit unless the request carries an
/// `Authorization` header, which an app must never ship.
abstract interface class GitHubReleaseCache {
  /// The answer kept for [url], or null.
  Future<GitHubCachedAnswer?> load(String url);

  /// Keeps [answer] for [url].
  Future<void> save(String url, GitHubCachedAnswer answer);
}

/// Releases of `github.com/<owner>/<repo>` that carry a manifest asset
/// ([manifestName], `release.json` by default).
///
/// Drafts, releases whose tag isn't a dotted version (`v1.2.0` and `1.2.0`
/// are; `nightly` isn't) and releases without a manifest are left out. With
/// a [tagPrefix], only tags starting with it count (as in
/// `remote_update_gate`'s `GitHubUpdateSource`).
///
/// A failure (offline, rate limited, no answer within [timeout], an answer
/// that isn't a JSON list) throws [UpdateFailure] at [UpdateStage.check],
/// with [UpdateFailure.retryAt] for a rate limit. GitHub allows 60
/// requests an hour per address without a token: check every few hours at
/// most; after a 403 or 429, nothing is asked until GitHub's `retry-after`
/// or reset time, or for a minute (doubling while it repeats) when it gives
/// none; two hours at most.
class GitHubReleaseSource implements ReleaseSource {
  /// The source for [owner]/[repo], reading the [perPage] most recent
  /// releases.
  GitHubReleaseSource({
    required this.owner,
    required this.repo,
    this.perPage = 30,
    this.manifestName = 'release.json',
    this.cache,
    this.userAgent = 'app_self_update',
    this.tagPrefix,
    this.timeout = const Duration(seconds: 20),
    http.Client Function()? clientFactory,
    DateTime Function()? clock,
    void Function(String message)? log,
  }) : _client = clientFactory ?? http.Client.new,
       _clock = clock ?? DateTime.now,
       _log = log ?? _noLog;

  final void Function(String message) _log;

  static void _noLog(String message) {}

  /// The repository's owner.
  final String owner;

  /// The repository.
  final String repo;

  /// How many recent releases are read (GitHub allows up to 100).
  final int perPage;

  /// The manifest asset's name.
  final String manifestName;

  /// Keeps the last list, when set.
  final GitHubReleaseCache? cache;

  /// The `User-Agent` GitHub requires.
  final String userAgent;

  /// When set, only tags starting with it count, and it is removed before
  /// the version is read (`app-v` for `app-v1.2.0`).
  final String? tagPrefix;

  /// How long GitHub may go without sending anything.
  final Duration timeout;

  final http.Client Function() _client;
  final DateTime Function() _clock;
  DateTime? _waitUntil;

  // The longest wait a rate limit can impose, and the first one when
  // GitHub gives no time.
  static const _maxWait = Duration(hours: 2);
  static const _firstWait = Duration(minutes: 1);

  // Rate-limited answers in a row, for the growing wait.
  var _strikes = 0;

  /// The largest manifest read, in bytes.
  static const maxManifestBytes = 256 * 1024;

  Uri get _listUrl => Uri.https(
    'api.github.com',
    '/repos/$owner/$repo/releases',
    {'per_page': '${perPage.clamp(1, 100)}'},
  );

  @override
  Future<List<ReleaseListing>> list() async {
    final now = _clock();
    final waitUntil = _waitUntil;
    if (waitUntil != null && now.isBefore(waitUntil)) {
      _log('GitHub: rate limited until $waitUntil');
      throw UpdateFailure(
        UpdateStage.check,
        'rate limited',
        host: _listUrl.host,
        retryAt: waitUntil,
      );
    }
    final url = _listUrl;
    final key = url.toString();
    final client = _client();
    try {
      GitHubCachedAnswer? kept;
      try {
        kept = await cache?.load(key);
      } catch (e) {
        _log('GitHub: reading the kept answer failed: $e');
      }
      // An answer kept by an older version may not parse: it is never
      // revalidated (a 304 would hand it back for good), the list is
      // fetched whole instead.
      final keptReleases = kept == null ? null : _decode(kept.body);
      final cached = keptReleases == null ? null : kept;
      final response = await client
          .get(
            url,
            headers: {
              'Accept': 'application/vnd.github+json',
              'X-GitHub-Api-Version': '2022-11-28',
              'User-Agent': userAgent,
              if (cached != null) 'If-None-Match': cached.etag,
            },
          )
          .timeout(timeout);
      if (response.statusCode == 200 || response.statusCode == 304) {
        _strikes = 0;
      }
      if (response.statusCode == 304 && keptReleases != null) {
        return _listings(keptReleases);
      }
      if (response.statusCode != 200) {
        final limited = _noteRateLimit(response, now);
        _log('GitHub answered ${response.statusCode} for $owner/$repo');
        throw UpdateFailure(
          UpdateStage.check,
          limited ? 'rate limited' : 'GitHub answered ${response.statusCode}',
          host: url.host,
          httpStatus: response.statusCode,
          retryAt: limited ? _waitUntil : null,
        );
      }
      // Checked before it is kept: a broken answer kept with its ETag would
      // come back on every 304.
      final releases = _decode(response.body);
      if (releases == null) {
        throw UpdateFailure(
          UpdateStage.check,
          'not a release list',
          host: url.host,
        );
      }
      final etag = response.headers['etag'];
      if (etag != null) {
        try {
          await cache?.save(
            key,
            GitHubCachedAnswer(etag: etag, body: response.body),
          );
        } catch (e) {
          _log('GitHub: keeping the answer failed: $e');
        }
      }
      return _listings(releases);
    } on UpdateFailure {
      rethrow;
    } catch (e) {
      _log('GitHub could not be read: $e');
      throw UpdateFailure(
        UpdateStage.check,
        'could not be reached',
        host: url.host,
      );
    } finally {
      client.close();
    }
  }

  List<Object?>? _decode(String body) {
    try {
      final json = jsonDecode(body);
      if (json is List) return json;
    } on FormatException {
      // Logged below.
    }
    _log('GitHub: the release list is not a JSON list');
    return null;
  }

  // True when [response] is a rate limit; then nothing is sent until
  // [_waitUntil].
  bool _noteRateLimit(http.Response response, DateTime now) {
    final status = response.statusCode;
    // GitHub answers a rate limit with 403 or 429. A secondary limit may
    // carry neither retry-after nor a zero remaining count, and on a public
    // release list a 403 is almost always a limit: it counts as one.
    if (status != 403 && status != 429) return false;
    final headers = response.headers;
    _strikes++;
    final retryAfter = int.tryParse(headers['retry-after'] ?? '');
    final reset = int.tryParse(headers['x-ratelimit-reset'] ?? '');
    var until = retryAfter != null
        ? now.add(Duration(seconds: retryAfter))
        : reset != null && (headers['x-ratelimit-remaining'] ?? '0') == '0'
        ? DateTime.fromMillisecondsSinceEpoch(reset * 1000, isUtc: true)
        : now;
    // No time given, or one already past (a clock ahead of GitHub's, a
    // retry-after of 0): GitHub's advice, a minute, longer each time in a
    // row.
    if (!until.isAfter(now)) {
      until = now.add(_firstWait * (1 << (_strikes - 1).clamp(0, 8)));
    }
    final longest = now.add(_maxWait);
    _waitUntil = until.isAfter(longest) ? longest : until;
    return true;
  }

  String? _versionOf(Object? tag) {
    if (tag is! String) return null;
    var text = tag.trim();
    final prefix = tagPrefix;
    if (prefix != null && prefix.isNotEmpty) {
      if (!text.startsWith(prefix)) return null;
      text = text.substring(prefix.length);
    }
    return versionFromTag(text);
  }

  List<ReleaseListing> _listings(List<Object?> json) {
    final listings = <ReleaseListing>[];
    for (final raw in json) {
      if (raw is! Map || raw['draft'] == true) continue;
      final version = _versionOf(raw['tag_name']);
      if (version == null) continue;
      final assets = <String, Uri>{};
      final rawAssets = raw['assets'];
      if (rawAssets is List) {
        for (final asset in rawAssets) {
          if (asset is! Map) continue;
          final name = asset['name'];
          final address = asset['browser_download_url'];
          final uri = address is String ? Uri.tryParse(address) : null;
          if (name is String && uri != null && uri.scheme == 'https') {
            assets[name] = uri;
          }
        }
      }
      final manifestUrl = assets[manifestName];
      if (manifestUrl == null) continue;
      final page = raw['html_url'] is String
          ? Uri.tryParse(raw['html_url'] as String)
          : null;
      final notes = raw['body'] is String ? raw['body'] as String : null;
      final prerelease = raw['prerelease'] == true;
      listings.add(
        ReleaseListing(
          version: version,
          prerelease: prerelease,
          load: () => _load(
            manifestUrl,
            version: version,
            assets: assets,
            page: page,
            notes: notes,
            prerelease: prerelease,
          ),
        ),
      );
    }
    return listings;
  }

  Future<UpdateRelease?> _load(
    Uri manifestUrl, {
    required String version,
    required Map<String, Uri> assets,
    required Uri? page,
    required String? notes,
    required bool prerelease,
  }) async {
    final client = _client();
    try {
      final request = http.Request('GET', manifestUrl)
        ..headers['User-Agent'] = userAgent;
      final response = await client.send(request).timeout(timeout);
      final status = response.statusCode;
      if (status != 200) {
        _log('release $version: its manifest answered $status');
        // A server error or a limit says nothing about the release itself.
        if (status >= 500 || status == 403 || status == 429) {
          throw UpdateFailure(
            UpdateStage.check,
            'its manifest answered $status',
            host: manifestUrl.host,
            httpStatus: status,
          );
        }
        return null;
      }
      // Read at most maxManifestBytes: a huge answer is refused as it comes.
      final bytes = <int>[];
      await for (final chunk in response.stream.timeout(timeout)) {
        bytes.addAll(chunk);
        if (bytes.length > maxManifestBytes) {
          _log('release $version: its manifest is too large');
          return null;
        }
      }
      final manifest = ReleaseManifest.parse(utf8.decode(bytes));
      if (manifest == null) {
        _log('release $version: its manifest could not be read');
      }
      return manifest?.toRelease(
        version: version,
        assets: assets,
        page: page,
        notes: notes,
        prerelease: prerelease,
      );
    } on UpdateFailure {
      rethrow;
    } catch (e) {
      // Offline or no answer in time: a release that may be there.
      _log('release $version: its manifest could not be read: $e');
      throw UpdateFailure(
        UpdateStage.check,
        'its manifest could not be reached',
        host: manifestUrl.host,
      );
    } finally {
      client.close();
    }
  }
}
