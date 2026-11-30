// The whole path with the real parts: a signed release, the real
// steadfast_downloader against a local server (a connection cut halfway
// included), the signature, size and hash checks, then the installer step
// (its process start faked).
import 'dart:convert';
import 'dart:io';

import 'package:app_self_update/app_self_update.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:steadfast_downloader/steadfast_downloader.dart';

class _Feed implements ReleaseSource {
  _Feed(this.releases);

  final List<UpdateRelease> releases;

  @override
  Future<List<ReleaseListing>> list() async => [
    for (final release in releases)
      ReleaseListing(version: release.version, load: () async => release),
  ];
}

void main() {
  final installer = List.generate(300000, (i) => (i * 7) % 256);
  late HttpServer server;
  late Directory dir;
  late List<String?> ranges;
  late List<int> served;
  var dropFirst = false;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('dsu-e2e-');
    ranges = [];
    served = installer;
    dropFirst = false;
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      final range = request.headers.value('range');
      ranges.add(range);
      final start = range == null
          ? 0
          : int.parse(RegExp(r'bytes=(\d+)-').firstMatch(range)!.group(1)!);
      final body = served.sublist(start);
      final response = request.response
        ..headers.contentType = ContentType.binary;
      if (range != null) {
        response.statusCode = HttpStatus.partialContent;
        response.headers.set(
          'content-range',
          'bytes $start-${served.length - 1}/${served.length}',
        );
      }
      response.contentLength = body.length;
      if (dropFirst) {
        // Half the file, then the connection cut: a dropped network.
        dropFirst = false;
        final socket = await response.detachSocket(writeHeaders: false);
        socket.write(
          'HTTP/1.1 200 OK\r\n'
          'content-type: application/octet-stream\r\n'
          'content-length: ${body.length}\r\n\r\n',
        );
        socket.add(body.sublist(0, body.length ~/ 2));
        await socket.flush();
        socket.destroy();
        return;
      }
      response.add(body);
      await response.close();
    });
  });

  tearDown(() async {
    await server.close(force: true);
    await dir.delete(recursive: true);
  });

  Future<UpdateRelease> signedRelease(SigningKey key) async {
    final file = File('${dir.path}/App-Setup-1.3.0.exe')
      ..writeAsBytesSync(installer);
    final entry = await signFile(
      key: key,
      message: appReleaseMessage('my_app'),
      target: 'windows-x64',
      version: '1.3.0',
      file: file,
    );
    final manifest = ReleaseManifest(files: {'windows-x64': entry});
    return manifest.toRelease(
      version: '1.3.0',
      assets: {
        entry.name: Uri.parse(
          'http://${server.address.host}:${server.port}/${entry.name}',
        ),
      },
    );
  }

  UpdateFetcher fetcher(String publicKey) => UpdateFetcher(
    downloader: SteadfastReleaseDownloader(
      downloader: StreamingDownloader(
        retryBase: const Duration(milliseconds: 10),
        retryCap: const Duration(milliseconds: 50),
      ),
    ),
    verifier: Ed25519Verifier.forApp('my_app', publicKeys: [publicKey]),
    folder: Directory('${dir.path}/updates'),
  );

  test(
    'find, verify, download through a dropped connection, install',
    () async {
      final key = await SigningKey.generate();
      final release = await signedRelease(key);
      dropFirst = true;

      final choice = await findUpdate(
        _Feed([release]),
        targets: ['windows-x64'],
        current: '1.2.0',
      );
      expect(choice, isNotNull);

      final progress = <int>[];
      final file = await fetcher(
        await key.publicKey(),
      ).fetch(choice!, onProgress: (got, _) => progress.add(got));

      expect(file.readAsBytesSync(), installer);
      expect(file.parent.path, endsWith('updates'));
      // The second request went on from the bytes the first one left.
      expect(ranges.first, isNull);
      expect(ranges.last, startsWith('bytes='));
      expect(progress, isNotEmpty);

      final started = <List<String>>[];
      var quit = false;
      final start = await WindowsInnoInstaller(
        quit: () async => quit = true,
        extraSwitches: ['/UPDATE'],
        installKind: InstallKind.perUser,
        start: (exe, args) async => started.add([exe, ...args]),
      ).install(file, choice.file);

      expect(start, InstallStart.quitting);

      expect(started.single.first, file.path);
      expect(started.single, contains('/VERYSILENT'));
      expect(quit, isTrue);
    },
  );

  test('a release signed by another key never downloads', () async {
    final key = await SigningKey.generate();
    final other = await SigningKey.generate();
    final release = await signedRelease(other);
    final choice = UpdateChoice(release, release.files['windows-x64']!);

    await expectLater(
      fetcher(await key.publicKey()).fetch(choice),
      throwsA(
        isA<UpdateFailure>().having(
          (e) => e.stage,
          'stage',
          UpdateStage.signature,
        ),
      ),
    );
    expect(ranges, isEmpty);
  });

  test('a server sending another file is refused before it is saved', () async {
    final key = await SigningKey.generate();
    final release = await signedRelease(key);
    served = List.filled(1234, 1);
    final choice = UpdateChoice(release, release.files['windows-x64']!);

    await expectLater(
      fetcher(await key.publicKey()).fetch(choice),
      throwsA(
        isA<UpdateFailure>().having((e) => e.stage, 'stage', UpdateStage.size),
      ),
    );
    expect(
      File('${dir.path}/updates/App-Setup-1.3.0.exe').existsSync(),
      isFalse,
    );
    expect(
      File('${dir.path}/updates/App-Setup-1.3.0.exe.part').existsSync(),
      isFalse,
    );
  });

  test('the facade end to end, then the next start confirms it', () async {
    final key = await SigningKey.generate();
    final release = await signedRelease(key);
    dropFirst = true;
    final started = <List<String>>[];
    var quits = 0;
    final recovery = FileRecoveryStore(File('${dir.path}/pending.json'));
    final publicKey = await key.publicKey();
    AppSelfUpdate app(String current) => AppSelfUpdate(
      source: _Feed([release]),
      appId: 'my_app',
      publicKeys: [publicKey],
      currentVersion: current,
      quit: () async => quits++,
      targets: const ['windows-x64'],
      installer: WindowsInnoInstaller(
        quit: () async => quits++,
        extraSwitches: ['/UPDATE'],
        installKind: InstallKind.perUser,
        start: (exe, args) async => started.add([exe, ...args]),
      ),
      downloader: SteadfastReleaseDownloader(
        downloader: StreamingDownloader(
          retryBase: const Duration(milliseconds: 10),
          retryCap: const Duration(milliseconds: 50),
        ),
      ),
      folder: Directory('${dir.path}/updates'),
      recovery: recovery,
    );

    final updater = app('1.2.0');
    expect(await updater.confirmStart(), isA<StartNothing>());
    final update = (await updater.check())!;
    final file = await updater.download(update);
    expect(file.readAsBytesSync(), installer);
    expect(ranges.last, startsWith('bytes='));
    expect(await updater.install(update, file), InstallStart.quitting);
    expect(started.single, containsAllInOrder([file.path, '/VERYSILENT']));
    expect(quits, 1);

    final check = await app('1.3.0').confirmStart();
    expect(check, isA<StartInstalled>());
    expect(await recovery.load(), isNull);
  });

  group('the GitHub factory', () {
    AppSelfUpdate github(http.Client Function() client, String publicKey) =>
        AppSelfUpdate.github(
          owner: 'o',
          repo: 'r',
          appId: 'my_app',
          publicKeys: [publicKey],
          currentVersion: '1.2.0',
          quit: () async {},
          targets: const ['windows-x64'],
          folder: Directory('${dir.path}/updates'),
          clientFactory: client,
        );

    test('offline, check() says so instead of "up to date"', () async {
      final key = await SigningKey.generate();
      final updater = github(
        () => MockClient((_) async => throw http.ClientException('offline')),
        await key.publicKey(),
      );

      await expectLater(
        updater.check(),
        throwsA(
          isA<UpdateFailure>()
              .having((e) => e.stage, 'stage', UpdateStage.check)
              .having((e) => e.host, 'host', 'api.github.com'),
        ),
      );
    });

    test('its client factory serves the download too', () async {
      final key = await SigningKey.generate();
      final file = File('${dir.path}/App-Setup-1.3.0.exe')
        ..writeAsBytesSync(installer);
      final entry = await signFile(
        key: key,
        message: appReleaseMessage('my_app'),
        target: 'windows-x64',
        version: '1.3.0',
        file: file,
      );
      final manifest = jsonEncode(
        ReleaseManifest(files: {'windows-x64': entry}).toJson(),
      );
      const base = 'https://github.com/o/r/releases/download/v1.3.0';
      final asked = <Uri>[];
      final updater = github(
        () => MockClient((request) async {
          asked.add(request.url);
          if (request.url.host == 'api.github.com') {
            return http.Response(
              jsonEncode([
                {
                  'tag_name': 'v1.3.0',
                  'assets': [
                    for (final name in [entry.name, 'release.json'])
                      {'name': name, 'browser_download_url': '$base/$name'},
                  ],
                },
              ]),
              200,
            );
          }
          return request.url.path.endsWith('release.json')
              ? http.Response(manifest, 200)
              : http.Response.bytes(installer, 200);
        }),
        await key.publicKey(),
      );

      final choice = await updater.check();
      final downloaded = await updater.download(choice!);

      expect(downloaded.readAsBytesSync(), installer);
      expect(asked.last.path, endsWith(entry.name));
    });
  });
}
