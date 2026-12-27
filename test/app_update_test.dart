import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mvp/app_update.dart';

final Uri _apkUrl = Uri.parse(
  'https://github.com/pro047/Neemba_Front/releases/download/v1.2.0/neemba-v1.2.0.apk',
);

Map<String, Object?> _asset(String name, {Object? size = 30, String? url}) => {
  'name': name,
  'size': size,
  'browser_download_url':
      url ?? 'https://github.com/pro047/Neemba_Front/releases/download/x/$name',
};

Map<String, Object?> _release({
  String? tag = 'v1.2.0',
  bool draft = false,
  bool prerelease = false,
  List<Map<String, Object?>>? assets,
}) => {
  'tag_name': ?tag,
  'draft': draft,
  'prerelease': prerelease,
  'assets':
      assets ??
      [
        _asset('notes.txt', size: 5),
        _asset('neemba-v1.2.0.apk', size: 51616214, url: _apkUrl.toString()),
      ],
};

/// Round-trips through JSON so the parser sees what jsonDecode really yields.
Object? _decoded(Object? value) => jsonDecode(jsonEncode(value));

class _FakePlatform implements AppUpdatePlatform {
  _FakePlatform({
    this.version = '1.1.0',
    this.dir,
    this.installResult = InstallOutcome.started,
  });

  String? version;
  String? dir;
  InstallOutcome installResult;
  final List<String> installPaths = <String>[];
  int openSettingsCalls = 0;

  @override
  Future<String?> installedVersionName() async => version;

  @override
  Future<String?> updateDirectory() async => dir;

  @override
  Future<InstallOutcome> installApk(String path) async {
    installPaths.add(path);
    return installResult;
  }

  @override
  Future<void> openInstallSettings() async {
    openSettingsCalls++;
  }
}

typedef _Rec = (String, Map<String, Object?>);

List<_Rec> _events(List<_Rec> all, String name) =>
    all.where((e) => e.$1 == name).toList();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('app_update_test'));
  tearDown(() {
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  group('AC-1 isNewerVersion / parseVersionName', () {
    test('AC-1 PRD US-1 examples against installed 1.1.0', () {
      expect(isNewerVersion(latestTag: 'v1.2.0', installed: '1.1.0'), isTrue);
      expect(isNewerVersion(latestTag: 'v1.1.0', installed: '1.1.0'), isFalse);
      expect(isNewerVersion(latestTag: 'v1.0.9', installed: '1.1.0'), isFalse);
      expect(isNewerVersion(latestTag: 'v1.10.0', installed: '1.1.0'), isTrue);
    });

    test('AC-1 numeric (not string) comparison, missing segments, +build', () {
      expect(isNewerVersion(latestTag: 'v1.10.0', installed: '1.9.0'), isTrue);
      expect(isNewerVersion(latestTag: 'v1.1.0', installed: '1.1'), isFalse);
      expect(isNewerVersion(latestTag: 'v1.1.0', installed: '1.1.0+3'), isFalse);
      // Boundary: a missing trailing segment counts as 0 on the tag side too.
      expect(isNewerVersion(latestTag: 'v1.1', installed: '1.1.0'), isFalse);
      expect(isNewerVersion(latestTag: 'v1.1.1', installed: '1.1'), isTrue);
    });

    test('AC-1 unparsable tag or installed version → false', () {
      for (final tag in ['v1.2.0-beta', 'latest', '']) {
        expect(
          isNewerVersion(latestTag: tag, installed: '1.1.0'),
          isFalse,
          reason: 'tag "$tag"',
        );
      }
      expect(isNewerVersion(latestTag: 'v9.0.0', installed: ''), isFalse);
      expect(isNewerVersion(latestTag: 'v9.0.0', installed: 'abc'), isFalse);
    });

    test('AC-1 parseVersionName', () {
      expect(parseVersionName('v1.2.0'), [1, 2, 0]);
      expect(parseVersionName('V1.2.0'), [1, 2, 0]);
      expect(parseVersionName('1.2.0'), [1, 2, 0]);
      expect(parseVersionName('1.2.0+3'), [1, 2, 0]);
      expect(parseVersionName('1.x'), isNull);
      expect(parseVersionName(''), isNull);
      expect(parseVersionName('1..2'), isNull);
      expect(parseVersionName('v1.2.0-beta'), isNull);
    });
  });

  group('AC-2 parseLatestRelease', () {
    test('AC-2 normal body picks neemba-<tag>.apk and copies its fields', () {
      final info = parseLatestRelease(_decoded(_release()));
      expect(info, isNotNull);
      expect(info!.tag, 'v1.2.0');
      expect(info.version, '1.2.0');
      expect(info.apkName, 'neemba-v1.2.0.apk');
      expect(info.apkUrl, _apkUrl);
      expect(info.apkSize, 51616214);
    });

    test('AC-2 prefers neemba-<tag>.apk even when another .apk comes first', () {
      final info = parseLatestRelease(
        _decoded(
          _release(
            assets: [
              _asset('other.apk', size: 1),
              _asset('neemba-v1.2.0.apk', size: 2),
            ],
          ),
        ),
      );
      expect(info!.apkName, 'neemba-v1.2.0.apk');
      expect(info.apkSize, 2);
    });

    test('AC-2 a single differently named .apk is used', () {
      final info = parseLatestRelease(
        _decoded(
          _release(
            assets: [
              _asset('readme.md', size: 1),
              _asset('app-release.APK', size: 7),
            ],
          ),
        ),
      );
      expect(info!.apkName, 'app-release.APK');
      expect(info.apkSize, 7);
      expect(
        info.apkUrl.toString(),
        'https://github.com/pro047/Neemba_Front/releases/download/x/app-release.APK',
      );
    });

    test('AC-2 size missing or not an int → apkSize null', () {
      final noSize = parseLatestRelease(
        _decoded(_release(assets: [_asset('neemba-v1.2.0.apk', size: null)])),
      );
      expect(noSize!.apkSize, isNull);
      final strSize = parseLatestRelease(
        _decoded(_release(assets: [_asset('neemba-v1.2.0.apk', size: '30')])),
      );
      expect(strSize!.apkSize, isNull);
    });

    test('AC-2 rejected bodies → null', () {
      expect(parseLatestRelease(_decoded(_release(assets: []))), isNull);
      expect(
        parseLatestRelease(_decoded(_release(assets: [_asset('notes.txt')]))),
        isNull,
      );
      expect(parseLatestRelease(_decoded(_release(draft: true))), isNull);
      expect(parseLatestRelease(_decoded(_release(prerelease: true))), isNull);
      expect(parseLatestRelease(_decoded(_release(tag: null))), isNull);
      expect(parseLatestRelease(_decoded(_release(tag: ''))), isNull);
      expect(parseLatestRelease(_decoded([_release()])), isNull);
      expect(parseLatestRelease(null), isNull);
      expect(parseLatestRelease('v1.2.0'), isNull);
    });

    test('AC-2 an .apk without an https url is not offered', () {
      final info = parseLatestRelease(
        _decoded(
          _release(
            assets: [
              _asset('neemba-v1.2.0.apk', url: 'http://example.com/a.apk'),
            ],
          ),
        ),
      );
      expect(info, isNull);
    });
  });

  group('AC-3 fetchLatestRelease', () {
    test('AC-3 newer release: one GET to kLatestReleaseUrl with User-Agent', () async {
      final requests = <http.BaseRequest>[];
      final client = MockClient((req) async {
        requests.add(req);
        return http.Response(jsonEncode(_release()), 200);
      });

      final result = await fetchLatestRelease(
        client: client,
        installedVersion: '1.1.0',
      );

      expect(result.release, isNotNull);
      expect(result.release!.tag, 'v1.2.0');
      expect(result.failure, CheckFailure.none);
      expect(result.latestTag, 'v1.2.0');
      expect(requests, hasLength(1));
      expect(requests.single.method, 'GET');
      expect(requests.single.url, kLatestReleaseUrl);
      expect(
        requests.single.url.toString(),
        'https://api.github.com/repos/pro047/Neemba_Front/releases/latest',
      );
      final ua = requests.single.headers.entries
          .where((e) => e.key.toLowerCase() == 'user-agent')
          .map((e) => e.value)
          .toList();
      expect(ua, hasLength(1));
      expect(ua.single, isNotEmpty);
    });

    test('AC-3 same version → release null, failure none', () async {
      final client = MockClient(
        (_) async => http.Response(jsonEncode(_release(tag: 'v1.1.0')), 200),
      );
      final result = await fetchLatestRelease(
        client: client,
        installedVersion: '1.1.0',
      );
      expect(result.release, isNull);
      expect(result.failure, CheckFailure.none);
      expect(result.latestTag, 'v1.1.0');
    });

    test('AC-3 non-200 statuses → failure status with the code', () async {
      for (final code in [404, 403, 500]) {
        final client = MockClient((_) async => http.Response('{}', code));
        final result = await fetchLatestRelease(
          client: client,
          installedVersion: '1.1.0',
        );
        expect(result.release, isNull, reason: '$code');
        expect(result.failure, CheckFailure.status, reason: '$code');
        expect(result.status, code);
      }
    });

    test('AC-3 body that is not JSON → badBody', () async {
      final client = MockClient(
        (_) async => http.Response('<html>rate limited</html>', 200),
      );
      final result = await fetchLatestRelease(
        client: client,
        installedVersion: '1.1.0',
      );
      expect(result.release, isNull);
      expect(result.failure, CheckFailure.badBody);
    });

    test('AC-3 newer tag without an .apk asset → noApk', () async {
      final client = MockClient(
        (_) async => http.Response(
          jsonEncode(_release(assets: [_asset('notes.txt')])),
          200,
        ),
      );
      final result = await fetchLatestRelease(
        client: client,
        installedVersion: '1.1.0',
      );
      expect(result.release, isNull);
      expect(result.failure, CheckFailure.noApk);
    });

    test('AC-3 ClientException → network, never throws', () async {
      final client = MockClient(
        (_) async => throw http.ClientException('offline'),
      );
      final result = await fetchLatestRelease(
        client: client,
        installedVersion: '1.1.0',
      );
      expect(result.release, isNull);
      expect(result.failure, CheckFailure.network);
    });

    test('AC-3 response slower than timeout → timeout', () async {
      final client = MockClient((_) async {
        await Future<void>.delayed(const Duration(milliseconds: 200));
        return http.Response(jsonEncode(_release()), 200);
      });
      final result = await fetchLatestRelease(
        client: client,
        installedVersion: '1.1.0',
        timeout: const Duration(milliseconds: 50),
      );
      expect(result.release, isNull);
      expect(result.failure, CheckFailure.timeout);
    });

    test('AC-3 response that never comes is still bounded by timeout', () async {
      final never = Completer<http.Response>();
      final client = MockClient((_) => never.future);
      final result = await fetchLatestRelease(
        client: client,
        installedVersion: '1.1.0',
        timeout: const Duration(milliseconds: 50),
      ).timeout(const Duration(seconds: 2));
      expect(result.failure, CheckFailure.timeout);
    });

    test('AC-3 kUpdateCheckTimeout is 10 seconds (D:406)', () {
      expect(kUpdateCheckTimeout, const Duration(seconds: 10));
    });
  });

  group('AC-4 clearUpdateDirectory', () {
    test('AC-4 deletes entries but keeps the folder', () async {
      final dir = Directory('${tmp.path}/updates')..createSync();
      File('${dir.path}/old.apk').writeAsStringSync('a');
      File('${dir.path}/older.apk').writeAsStringSync('b');

      await clearUpdateDirectory(dir);

      expect(dir.existsSync(), isTrue);
      expect(dir.listSync(), isEmpty);
    });

    test('AC-4 missing folder → no exception, nothing created', () async {
      final dir = Directory('${tmp.path}/nope');
      await clearUpdateDirectory(dir);
      expect(dir.existsSync(), isFalse);
    });
  });

  group('AC-5 downloadApk success and failure', () {
    test('AC-5 three chunks → DownloadDone, bytes match, progress monotonic', () async {
      final chunks = [
        List<int>.filled(10, 1),
        List<int>.filled(10, 2),
        List<int>.filled(10, 3),
      ];
      final client = MockClient.streaming(
        (_, _) async => http.StreamedResponse(
          Stream<List<int>>.fromIterable(chunks),
          200,
          contentLength: 30,
        ),
      );
      final target = File('${tmp.path}/a.apk');
      final progress = <(int, int?)>[];

      final outcome = await downloadApk(
        client: client,
        url: _apkUrl,
        target: target,
        onProgress: (r, t) => progress.add((r, t)),
        cancel: DownloadCancel(),
      );

      expect(outcome, isA<DownloadDone>());
      final done = outcome as DownloadDone;
      expect(done.path, target.path);
      expect(done.bytes, 30);
      expect(target.readAsBytesSync(), [...chunks[0], ...chunks[1], ...chunks[2]]);
      expect(progress.map((p) => p.$1).toList(), [10, 20, 30]);
      expect(progress.every((p) => p.$2 == 30), isTrue);
    });

    test('AC-5 expectedSize wins over contentLength for total', () async {
      final client = MockClient.streaming(
        (_, _) async => http.StreamedResponse(
          Stream<List<int>>.fromIterable([List<int>.filled(4, 1)]),
          200,
        ),
      );
      final progress = <(int, int?)>[];
      final outcome = await downloadApk(
        client: client,
        url: _apkUrl,
        target: File('${tmp.path}/b.apk'),
        expectedSize: 4,
        onProgress: (r, t) => progress.add((r, t)),
        cancel: DownloadCancel(),
      );
      expect(outcome, isA<DownloadDone>());
      expect(progress, [(4, 4)]);
    });

    test('AC-5 unknown size → total null', () async {
      final client = MockClient.streaming(
        (_, _) async => http.StreamedResponse(
          Stream<List<int>>.fromIterable([List<int>.filled(4, 1)]),
          200,
        ),
      );
      final progress = <(int, int?)>[];
      await downloadApk(
        client: client,
        url: _apkUrl,
        target: File('${tmp.path}/c.apk'),
        onProgress: (r, t) => progress.add((r, t)),
        cancel: DownloadCancel(),
      );
      expect(progress, [(4, null)]);
    });

    test('AC-5 received != expectedSize → DownloadFailed, file deleted', () async {
      final client = MockClient.streaming(
        (_, _) async => http.StreamedResponse(
          Stream<List<int>>.fromIterable([List<int>.filled(30, 1)]),
          200,
          contentLength: 30,
        ),
      );
      final target = File('${tmp.path}/a.apk');
      final outcome = await downloadApk(
        client: client,
        url: _apkUrl,
        target: target,
        expectedSize: 31,
        onProgress: (_, _) {},
        cancel: DownloadCancel(),
      );
      expect(outcome, isA<DownloadFailed>());
      expect(target.existsSync(), isFalse);
    });

    test('AC-5 404 → DownloadFailed, no file', () async {
      final client = MockClient.streaming(
        (_, _) async => http.StreamedResponse(
          Stream<List<int>>.fromIterable([utf8.encode('Not Found')]),
          404,
        ),
      );
      final target = File('${tmp.path}/a.apk');
      final progress = <int>[];
      final outcome = await downloadApk(
        client: client,
        url: _apkUrl,
        target: target,
        onProgress: (r, _) => progress.add(r),
        cancel: DownloadCancel(),
      );
      expect(outcome, isA<DownloadFailed>());
      expect(target.existsSync(), isFalse);
      expect(progress, isEmpty);
    });

    test('AC-5 stream error mid-way → DownloadFailed, file deleted', () async {
      final src = StreamController<List<int>>();
      final client = MockClient.streaming((_, _) async {
        src.add(List<int>.filled(10, 1));
        Timer(const Duration(milliseconds: 20), () {
          src.addError(const SocketException('reset'));
        });
        return http.StreamedResponse(src.stream, 200, contentLength: 100);
      });
      final target = File('${tmp.path}/a.apk');
      final outcome = await downloadApk(
        client: client,
        url: _apkUrl,
        target: target,
        onProgress: (_, _) {},
        cancel: DownloadCancel(),
      ).timeout(const Duration(seconds: 2));
      expect(outcome, isA<DownloadFailed>());
      expect(target.existsSync(), isFalse);
    });

    test('AC-5 send() throwing → DownloadFailed, never throws', () async {
      final client = MockClient.streaming(
        (_, _) async => throw http.ClientException('offline'),
      );
      final target = File('${tmp.path}/a.apk');
      final outcome = await downloadApk(
        client: client,
        url: _apkUrl,
        target: target,
        onProgress: (_, _) {},
        cancel: DownloadCancel(),
      ).timeout(const Duration(seconds: 2));
      expect(outcome, isA<DownloadFailed>());
      expect(target.existsSync(), isFalse);
    });
  });

  group('AC-6 downloadApk cancel', () {
    test('AC-6 DownloadCancel token is idempotent', () async {
      final cancel = DownloadCancel();
      expect(cancel.isCancelled, isFalse);
      var fired = 0;
      unawaited(cancel.whenCancelled.then((_) => fired++));
      cancel.cancel();
      cancel.cancel();
      await Future<void>.delayed(Duration.zero);
      expect(cancel.isCancelled, isTrue);
      expect(fired, 1);
    });

    test('AC-6 stalled after first chunk + cancel → Cancelled, file gone, source cancelled', () async {
      var sourceCancelled = false;
      final src = StreamController<List<int>>(
        onCancel: () => sourceCancelled = true,
      );
      final client = MockClient.streaming((_, _) async {
        src.add(List<int>.filled(10, 1));
        return http.StreamedResponse(src.stream, 200, contentLength: 100);
      });
      final target = File('${tmp.path}/a.apk');
      final cancel = DownloadCancel();
      final firstProgress = Completer<void>();

      final future = downloadApk(
        client: client,
        url: _apkUrl,
        target: target,
        onProgress: (_, _) {
          if (!firstProgress.isCompleted) firstProgress.complete();
        },
        cancel: cancel,
      );
      await firstProgress.future.timeout(const Duration(seconds: 1));
      cancel.cancel();
      final outcome = await future.timeout(const Duration(seconds: 1));

      expect(outcome, isA<DownloadCancelled>());
      expect(target.existsSync(), isFalse);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(sourceCancelled, isTrue);
    });

    test('AC-6 headers never arrive + cancel → Cancelled, no file', () async {
      final never = Completer<http.StreamedResponse>();
      final client = MockClient.streaming((_, _) => never.future);
      final target = File('${tmp.path}/a.apk');
      final cancel = DownloadCancel();

      final future = downloadApk(
        client: client,
        url: _apkUrl,
        target: target,
        onProgress: (_, _) {},
        cancel: cancel,
      );
      Timer(const Duration(milliseconds: 20), cancel.cancel);
      final outcome = await future.timeout(const Duration(seconds: 1));

      expect(outcome, isA<DownloadCancelled>());
      expect(target.existsSync(), isFalse);
    });

    test('AC-6 already cancelled before start → Cancelled, no file', () async {
      final client = MockClient.streaming(
        (_, _) async => http.StreamedResponse(
          Stream<List<int>>.fromIterable([List<int>.filled(10, 1)]),
          200,
        ),
      );
      final target = File('${tmp.path}/a.apk');
      final cancel = DownloadCancel()..cancel();
      final outcome = await downloadApk(
        client: client,
        url: _apkUrl,
        target: target,
        onProgress: (_, _) {},
        cancel: cancel,
      ).timeout(const Duration(seconds: 1));
      expect(outcome, isA<DownloadCancelled>());
      expect(target.existsSync(), isFalse);
    });

    test('AC-6 race: cancel near the idle deadline completes exactly once', () async {
      for (final ms in [40, 45, 50, 55, 60]) {
        final src = StreamController<List<int>>();
        final client = MockClient.streaming((_, _) async {
          src.add(List<int>.filled(10, 1));
          return http.StreamedResponse(src.stream, 200, contentLength: 100);
        });
        final target = File('${tmp.path}/race$ms.apk');
        final cancel = DownloadCancel();
        final errors = <Object>[];
        var completions = 0;
        final first = Completer<DownloadOutcome>();

        runZonedGuarded(() {
          downloadApk(
            client: client,
            url: _apkUrl,
            target: target,
            onProgress: (_, _) {},
            cancel: cancel,
            idleTimeout: const Duration(milliseconds: 50),
          ).then((o) {
            completions++;
            if (!first.isCompleted) first.complete(o);
          });
          Timer(Duration(milliseconds: ms), cancel.cancel);
        }, (e, _) => errors.add(e));

        final outcome = await first.future.timeout(const Duration(seconds: 1));
        // Let any late second terminal event land.
        await Future<void>.delayed(const Duration(milliseconds: 100));

        expect(completions, 1, reason: 'cancel at ${ms}ms');
        expect(
          outcome,
          anyOf(isA<DownloadCancelled>(), isA<DownloadFailed>()),
          reason: 'cancel at ${ms}ms',
        );
        expect(target.existsSync(), isFalse, reason: 'cancel at ${ms}ms');
        expect(errors, isEmpty, reason: 'cancel at ${ms}ms');
      }
    });

    test('AC-6 cancel after DownloadDone changes nothing and throws nothing', () async {
      final client = MockClient.streaming(
        (_, _) async => http.StreamedResponse(
          Stream<List<int>>.fromIterable([List<int>.filled(10, 1)]),
          200,
          contentLength: 10,
        ),
      );
      final target = File('${tmp.path}/a.apk');
      final cancel = DownloadCancel();
      final errors = <Object>[];
      final first = Completer<DownloadOutcome>();
      var completions = 0;

      runZonedGuarded(() {
        downloadApk(
          client: client,
          url: _apkUrl,
          target: target,
          onProgress: (_, _) {},
          cancel: cancel,
        ).then((o) {
          completions++;
          if (!first.isCompleted) first.complete(o);
        });
      }, (e, _) => errors.add(e));

      final outcome = await first.future.timeout(const Duration(seconds: 1));
      expect(outcome, isA<DownloadDone>());
      cancel.cancel();
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(completions, 1);
      expect(target.existsSync(), isTrue, reason: 'a finished APK must stay');
      expect(target.lengthSync(), 10);
      expect(errors, isEmpty);
    });
  });

  group('AC-7 downloadApk idle timeout', () {
    test('AC-7 silence after first chunk → DownloadFailed(TimeoutException)', () async {
      final src = StreamController<List<int>>();
      final client = MockClient.streaming((_, _) async {
        src.add(List<int>.filled(10, 1));
        return http.StreamedResponse(src.stream, 200, contentLength: 100);
      });
      final target = File('${tmp.path}/a.apk');
      final outcome = await downloadApk(
        client: client,
        url: _apkUrl,
        target: target,
        onProgress: (_, _) {},
        cancel: DownloadCancel(),
        idleTimeout: const Duration(milliseconds: 100),
      ).timeout(const Duration(seconds: 2));

      expect(outcome, isA<DownloadFailed>());
      expect((outcome as DownloadFailed).error, isA<TimeoutException>());
      expect(target.existsSync(), isFalse);
    });

    test('AC-7 headers never arrive → DownloadFailed', () async {
      final never = Completer<http.StreamedResponse>();
      final client = MockClient.streaming((_, _) => never.future);
      final target = File('${tmp.path}/a.apk');
      final outcome = await downloadApk(
        client: client,
        url: _apkUrl,
        target: target,
        onProgress: (_, _) {},
        cancel: DownloadCancel(),
        idleTimeout: const Duration(milliseconds: 100),
      ).timeout(const Duration(seconds: 2));

      expect(outcome, isA<DownloadFailed>());
      expect((outcome as DownloadFailed).error, isA<TimeoutException>());
      expect(target.existsSync(), isFalse);
    });

    test('AC-7 slow but steady (60ms chunks, idle 150ms) is never cut', () async {
      final client = MockClient.streaming(
        (_, _) async => http.StreamedResponse(
          Stream<List<int>>.periodic(
            const Duration(milliseconds: 60),
            (_) => List<int>.filled(10, 1),
          ).take(5),
          200,
          contentLength: 50,
        ),
      );
      final target = File('${tmp.path}/a.apk');
      final outcome = await downloadApk(
        client: client,
        url: _apkUrl,
        target: target,
        onProgress: (_, _) {},
        cancel: DownloadCancel(),
        idleTimeout: const Duration(milliseconds: 150),
      ).timeout(const Duration(seconds: 3));

      expect(outcome, isA<DownloadDone>());
      expect((outcome as DownloadDone).bytes, 50);
      expect(target.lengthSync(), 50);
    });

    test('AC-7 kUpdateDownloadIdleTimeout is 30 seconds (D:410)', () {
      expect(kUpdateDownloadIdleTimeout, const Duration(seconds: 30));
    });
  });

  group('AC-8 DefaultAppUpdateService.check', () {
    test('AC-8 old APK is deleted before the HTTP request', () async {
      final dir = Directory('${tmp.path}/updates')..createSync();
      final old = File('${dir.path}/old.apk')..writeAsStringSync('x');
      bool? oldExistedAtRequest;
      var requests = 0;
      final client = MockClient((_) async {
        requests++;
        oldExistedAtRequest = old.existsSync();
        return http.Response(jsonEncode(_release()), 200);
      });
      final service = DefaultAppUpdateService(
        client: client,
        platform: _FakePlatform(dir: dir.path),
        record: (_, _) {},
      );

      final release = await service.check();

      expect(requests, 1);
      expect(oldExistedAtRequest, isFalse);
      expect(dir.existsSync(), isTrue);
      expect(release, isNotNull);
      expect(release!.tag, 'v1.2.0');
    });

    test('AC-8 installed version unknown → no HTTP, null', () async {
      var requests = 0;
      final client = MockClient((_) async {
        requests++;
        return http.Response(jsonEncode(_release()), 200);
      });
      final service = DefaultAppUpdateService(
        client: client,
        platform: _FakePlatform(version: null, dir: tmp.path),
        record: (_, _) {},
      );
      expect(await service.check(), isNull);
      expect(requests, 0);
    });

    test('AC-8 update directory unavailable → check still runs', () async {
      final client = MockClient(
        (_) async => http.Response(jsonEncode(_release()), 200),
      );
      final service = DefaultAppUpdateService(
        client: client,
        platform: _FakePlatform(dir: null),
        record: (_, _) {},
      );
      final release = await service.check();
      expect(release?.tag, 'v1.2.0');
    });

    test('AC-8 every failure maps to null without throwing', () async {
      final service = DefaultAppUpdateService(
        client: MockClient((_) async => throw http.ClientException('x')),
        platform: _FakePlatform(dir: tmp.path),
        record: (_, _) {},
      );
      expect(await service.check(), isNull);
    });
  });

  group('AC-9 diagnostics records', () {
    test('AC-9 404 → one update.check result fail status 404', () async {
      final rec = <_Rec>[];
      final service = DefaultAppUpdateService(
        client: MockClient((_) async => http.Response('{}', 404)),
        platform: _FakePlatform(dir: tmp.path),
        record: (e, f) => rec.add((e, f)),
      );
      expect(await service.check(), isNull);
      final checks = _events(rec, 'update.check');
      expect(checks, hasLength(1));
      expect(checks.single.$2['result'], 'fail');
      expect(checks.single.$2['status'], 404);
    });

    test('AC-9 newer → one update.check result newer latest v1.2.0', () async {
      final rec = <_Rec>[];
      final service = DefaultAppUpdateService(
        client: MockClient(
          (_) async => http.Response(jsonEncode(_release()), 200),
        ),
        platform: _FakePlatform(dir: tmp.path),
        record: (e, f) => rec.add((e, f)),
      );
      expect(await service.check(), isNotNull);
      final checks = _events(rec, 'update.check');
      expect(checks, hasLength(1));
      expect(checks.single.$2['result'], 'newer');
      expect(checks.single.$2['latest'], 'v1.2.0');
      expect(checks.single.$2['installed'], '1.1.0');
    });

    test('AC-9 same version → one update.check result none', () async {
      final rec = <_Rec>[];
      final service = DefaultAppUpdateService(
        client: MockClient(
          (_) async =>
              http.Response(jsonEncode(_release(tag: 'v1.1.0')), 200),
        ),
        platform: _FakePlatform(dir: tmp.path),
        record: (e, f) => rec.add((e, f)),
      );
      expect(await service.check(), isNull);
      final checks = _events(rec, 'update.check');
      expect(checks, hasLength(1));
      expect(checks.single.$2['result'], 'none');
    });

    test('AC-9 cancelled download → one update.download result cancel', () async {
      final rec = <_Rec>[];
      final src = StreamController<List<int>>();
      final service = DefaultAppUpdateService(
        client: MockClient.streaming((_, _) async {
          src.add(List<int>.filled(10, 1));
          return http.StreamedResponse(src.stream, 200, contentLength: 100);
        }),
        platform: _FakePlatform(dir: tmp.path),
        record: (e, f) => rec.add((e, f)),
      );
      final release = ReleaseInfo(
        tag: 'v1.2.0',
        version: '1.2.0',
        apkName: 'neemba-v1.2.0.apk',
        apkUrl: _apkUrl,
        apkSize: 100,
      );
      final cancel = DownloadCancel();

      final outcome = await service
          .download(
            release,
            onProgress: (_, _) => cancel.cancel(),
            cancel: cancel,
          )
          .timeout(const Duration(seconds: 1));

      expect(outcome, isA<DownloadCancelled>());
      expect(File('${tmp.path}/neemba-v1.2.0.apk').existsSync(), isFalse);
      final downloads = _events(rec, 'update.download');
      expect(downloads, hasLength(1));
      expect(downloads.single.$2['result'], 'cancel');
    });

    test('AC-9 finished download lands in the update dir as apkName', () async {
      final rec = <_Rec>[];
      final service = DefaultAppUpdateService(
        client: MockClient.streaming(
          (_, _) async => http.StreamedResponse(
            Stream<List<int>>.fromIterable([List<int>.filled(3, 1)]),
            200,
          ),
        ),
        platform: _FakePlatform(dir: tmp.path),
        record: (e, f) => rec.add((e, f)),
      );
      final release = ReleaseInfo(
        tag: 'v1.2.0',
        version: '1.2.0',
        apkName: 'neemba-v1.2.0.apk',
        apkUrl: _apkUrl,
        apkSize: 3,
      );
      final outcome = await service
          .download(release, onProgress: (_, _) {}, cancel: DownloadCancel())
          .timeout(const Duration(seconds: 1));

      expect(outcome, isA<DownloadDone>());
      final expected = File('${tmp.path}/neemba-v1.2.0.apk');
      expect(File((outcome as DownloadDone).path).absolute.path, expected.absolute.path);
      expect(expected.lengthSync(), 3);
      final downloads = _events(rec, 'update.download');
      expect(downloads, hasLength(1));
      expect(downloads.single.$2['result'], 'ok');
      expect(downloads.single.$2['bytes'], 3);
    });

    test('AC-9 install needsPermission → one update.install record', () async {
      final rec = <_Rec>[];
      final platform = _FakePlatform(
        dir: tmp.path,
        installResult: InstallOutcome.needsPermission,
      );
      final service = DefaultAppUpdateService(
        client: MockClient((_) async => http.Response('{}', 500)),
        platform: platform,
        record: (e, f) => rec.add((e, f)),
      );

      expect(await service.install('/x/a.apk'), InstallOutcome.needsPermission);
      expect(platform.installPaths, ['/x/a.apk']);
      final installs = _events(rec, 'update.install');
      expect(installs, hasLength(1));
      expect(installs.single.$2['result'], 'needsPermission');
    });

    test('AC-9 openInstallSettings forwards to the platform', () async {
      final platform = _FakePlatform(dir: tmp.path);
      final service = DefaultAppUpdateService(
        client: MockClient((_) async => http.Response('{}', 500)),
        platform: platform,
        record: (_, _) {},
      );
      await service.openInstallSettings();
      expect(platform.openSettingsCalls, 1);
    });
  });

  group('AC-17 no print in new lib files', () {
    test('AC-17 lib/app_update*.dart contain no print( / debugPrint(', () {
      for (final path in ['lib/app_update.dart', 'lib/app_update_prompt.dart']) {
        final file = File(path);
        expect(file.existsSync(), isTrue, reason: '$path must exist');
        final text = file.readAsStringSync();
        expect('print('.allMatches(text).length, 0, reason: path);
        expect('debugPrint('.allMatches(text).length, 0, reason: path);
      }
    });
  });

  group('AC-21 MethodChannelAppUpdatePlatform contract', () {
    const channel = MethodChannel('app.neemba.translation/app_update');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

    tearDown(() => messenger.setMockMethodCallHandler(channel, null));

    test('AC-21 channel and method names', () {
      expect(kAppUpdateChannelName, 'app.neemba.translation/app_update');
      expect(kAppUpdateVersionName, 'versionName');
      expect(kAppUpdateDirectory, 'updateDirectory');
      expect(kAppUpdateInstall, 'installApk');
      expect(kAppUpdateOpenInstallSettings, 'openInstallSettings');
      expect(
        MethodChannelAppUpdatePlatform.channel.name,
        'app.neemba.translation/app_update',
      );
    });

    test('AC-21 methods and arguments sent to MainActivity', () async {
      final recorded = <(String, Object?)>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        recorded.add((call.method, call.arguments));
        return switch (call.method) {
          'versionName' => '1.1.0',
          'updateDirectory' => '/data/files/updates',
          'installApk' => 'started',
          _ => null,
        };
      });
      const platform = MethodChannelAppUpdatePlatform();

      expect(await platform.installedVersionName(), '1.1.0');
      expect(await platform.updateDirectory(), '/data/files/updates');
      expect(await platform.installApk('/x/a.apk'), InstallOutcome.started);
      await platform.openInstallSettings();

      expect(recorded, hasLength(4));
      expect(recorded[0], ('versionName', null));
      expect(recorded[1], ('updateDirectory', null));
      expect(recorded[2].$1, 'installApk');
      expect(recorded[2].$2, {'path': '/x/a.apk'});
      expect(recorded[3], ('openInstallSettings', null));
    });

    test('installedVersionWithBuild asks for versionWithBuild', () async {
      final recorded = <(String, Object?)>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        recorded.add((call.method, call.arguments));
        return '1.3.0+5';
      });
      const platform = MethodChannelAppUpdatePlatform();

      expect(await platform.installedVersionWithBuild(), '1.3.0+5');
      expect(recorded, [('versionWithBuild', null)]);
    });

    test('installedVersionWithBuild is null on a missing or failing handler',
        () async {
      const platform = MethodChannelAppUpdatePlatform();
      expect(await platform.installedVersionWithBuild(), isNull);

      messenger.setMockMethodCallHandler(channel, (call) async {
        throw PlatformException(code: 'unavailable', message: 'boom');
      });
      expect(await platform.installedVersionWithBuild(), isNull);
    });

    // A name mismatch would only drop the version silently on a device.
    test('MainActivity handles both version methods', () {
      final source = File(
        'android/app/src/main/kotlin/app/neemba/translation/MainActivity.kt',
      ).readAsStringSync();
      expect(source, contains('"versionName" -> result.success('));
      expect(source, contains('"versionWithBuild" -> result.success('));
    });

    test('AC-21 install replies map to InstallOutcome', () async {
      String reply = 'needsPermission';
      messenger.setMockMethodCallHandler(channel, (call) async => reply);
      const platform = MethodChannelAppUpdatePlatform();

      expect(await platform.installApk('/x/a.apk'), InstallOutcome.needsPermission);
      reply = 'failed';
      expect(await platform.installApk('/x/a.apk'), InstallOutcome.failed);
      reply = 'started';
      expect(await platform.installApk('/x/a.apk'), InstallOutcome.started);
      reply = 'weird';
      expect(await platform.installApk('/x/a.apk'), InstallOutcome.failed);
    });

    test('AC-21 null install reply → failed', () async {
      messenger.setMockMethodCallHandler(channel, (call) async => null);
      const platform = MethodChannelAppUpdatePlatform();
      expect(await platform.installApk('/x/a.apk'), InstallOutcome.failed);
    });

    test('AC-21 no handler (MissingPluginException) is swallowed', () async {
      const platform = MethodChannelAppUpdatePlatform();
      expect(await platform.installedVersionName(), isNull);
      expect(await platform.updateDirectory(), isNull);
      expect(await platform.installApk('/x/a.apk'), InstallOutcome.failed);
      await expectLater(platform.openInstallSettings(), completes);
    });

    test('AC-21 PlatformException is swallowed', () async {
      messenger.setMockMethodCallHandler(channel, (call) async {
        throw PlatformException(code: 'unavailable', message: 'boom');
      });
      const platform = MethodChannelAppUpdatePlatform();
      expect(await platform.installedVersionName(), isNull);
      expect(await platform.updateDirectory(), isNull);
      expect(await platform.installApk('/x/a.apk'), InstallOutcome.failed);
      await expectLater(platform.openInstallSettings(), completes);
    });
  });
}
