import 'dart:io';

import 'package:app_self_update/core.dart';
import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter_test/flutter_test.dart';

final _good = List.generate(1000, (i) => i % 256);
final _goodSha = crypto.sha256.convert(_good).toString();

/// Writes [bytes] (when given) and answers [end].
class _Downloader implements ReleaseDownloader {
  _Downloader(this.end, {this.bytes});

  final DownloadEnd end;
  final List<int>? bytes;
  final calls = <Map<String, Object?>>[];

  @override
  Future<DownloadAttempt> download({
    required Uri url,
    required String path,
    required int expectedSize,
    required String expectedSha256,
    List<Uri> mirrors = const [],
    void Function(int got, int total)? onProgress,
  }) async {
    calls.add({
      'url': url,
      'mirrors': mirrors,
      'size': expectedSize,
      'sha': expectedSha256,
    });
    if (bytes != null) File(path).writeAsBytesSync(bytes!);
    return DownloadAttempt(end, error: 'scripted');
  }

  @override
  Future<void> cancelAll() async {}
}

class _Refuse implements ReleaseVerifier {
  @override
  Future<bool> verify(UpdateRelease release, UpdateFile file) async => false;
}

Matcher _stage(UpdateStage stage) =>
    throwsA(isA<UpdateFailure>().having((e) => e.stage, 'stage', stage));

void main() {
  late Directory folder;

  setUp(() async {
    folder = await Directory.systemTemp.createTemp('asu-fetch-');
  });
  tearDown(() => folder.delete(recursive: true));

  UpdateChoice choice() {
    final file = UpdateFile(
      target: 'windows-x64',
      name: 'App-Setup.exe',
      url: Uri.parse('https://first.example/App-Setup.exe'),
      mirrors: [Uri.parse('https://m1.example/App-Setup.exe')],
      sha256: _goodSha,
      size: _good.length,
    );
    return UpdateChoice(
      UpdateRelease(version: '1.3.0', files: {'windows-x64': file}),
      file,
    );
  }

  UpdateFetcher fetcher(ReleaseDownloader downloader, {ReleaseVerifier? v}) =>
      UpdateFetcher(
        downloader: downloader,
        verifier: v ?? const HashOnlyVerifier(),
        folder: folder,
      );

  test('one download with the signed size, hash and mirrors', () async {
    final downloader = _Downloader(DownloadEnd.completed, bytes: _good);

    final file = await fetcher(downloader).fetch(choice());

    expect(file.parent.path, folder.path);
    expect(file.readAsBytesSync(), _good);
    expect(downloader.calls.single['size'], _good.length);
    expect(downloader.calls.single['sha'], _goodSha);
    expect(
      (downloader.calls.single['mirrors']! as List).single.toString(),
      'https://m1.example/App-Setup.exe',
    );
  });

  test('an untrusted release is refused before any download', () async {
    final downloader = _Downloader(DownloadEnd.completed, bytes: _good);

    await expectLater(
      fetcher(downloader, v: _Refuse()).fetch(choice()),
      _stage(UpdateStage.signature),
    );
    expect(downloader.calls, isEmpty);
  });

  test('each way a download ends maps to its stage', () async {
    await expectLater(
      fetcher(_Downloader(DownloadEnd.hashMismatch)).fetch(choice()),
      _stage(UpdateStage.sha256),
    );
    await expectLater(
      fetcher(_Downloader(DownloadEnd.diskFull)).fetch(choice()),
      _stage(UpdateStage.space),
    );
    await expectLater(
      fetcher(_Downloader(DownloadEnd.cancelled)).fetch(choice()),
      _stage(UpdateStage.cancelled),
    );
    await expectLater(
      fetcher(_Downloader(DownloadEnd.failed)).fetch(choice()),
      throwsA(
        isA<UpdateFailure>()
            .having((e) => e.stage, 'stage', UpdateStage.download)
            .having((e) => e.host, 'host', 'first.example'),
      ),
    );
  });

  test('a downloader that skipped the checks is caught afterwards', () async {
    final wrongHash = _Downloader(
      DownloadEnd.completed,
      bytes: List.filled(_good.length, 9),
    );
    await expectLater(
      fetcher(wrongHash).fetch(choice()),
      _stage(UpdateStage.sha256),
    );
    expect(File('${folder.path}/App-Setup.exe').existsSync(), isFalse);

    final wrongSize = _Downloader(DownloadEnd.completed, bytes: [1, 2, 3]);
    await expectLater(
      fetcher(wrongSize).fetch(choice()),
      _stage(UpdateStage.size),
    );
  });

  test(
    'a file already checked in the folder is not downloaded again',
    () async {
      File('${folder.path}/App-Setup.exe').writeAsBytesSync(_good);
      final downloader = _Downloader(DownloadEnd.failed);

      final file = await fetcher(downloader).fetch(choice());

      expect(downloader.calls, isEmpty);
      expect(file.readAsBytesSync(), _good);
    },
  );
}
