import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mvp/diagnostics.dart';
import 'package:mvp/node_ws_client.dart';
import 'package:mvp/ws_client.dart';

void main() {
  group('wsUrlWithLang', () {
    // AC-401
    test('AC-401 sessionId 를 그대로 두고 lang=en-US 를 붙인다', () {
      final uri = Uri.parse(
        wsUrlWithLang('wss://neemba.app/ws?sessionId=abc', 'en-US'),
      );
      expect(uri.queryParameters, {'sessionId': 'abc', 'lang': 'en-US'});
      expect(uri.scheme, 'wss');
      expect(uri.host, 'neemba.app');
      expect(uri.path, '/ws');
    });

    // AC-402
    test('AC-402 SW 는 대문자 그대로 실린다', () {
      final uri = Uri.parse(
        wsUrlWithLang('wss://neemba.app/ws?sessionId=abc', 'SW'),
      );
      expect(uri.queryParameters['lang'], 'SW');
      expect(uri.queryParameters['sessionId'], 'abc');
      expect(uri.queryParameters, {'sessionId': 'abc', 'lang': 'SW'});
    });

    // AC-403
    test('AC-403 서버가 준 lang 은 덮어쓴다 — 키는 하나', () {
      final out = wsUrlWithLang('ws://h/ws?sessionId=s1&lang=ko', 'en-US');
      final uri = Uri.parse(out);
      expect(uri.queryParameters, {'sessionId': 's1', 'lang': 'en-US'});
      expect(uri.queryParametersAll['lang'], ['en-US']);
      expect(RegExp('lang=').allMatches(out).length, 1);
    });

    // AC-401 경계: 쿼리가 없는 URL, 포트 보존, 두 번 적용해도 같은 결과.
    test('AC-401 경계 쿼리 없는 URL 에도 lang 만 붙고 포트·경로는 그대로', () {
      final uri = Uri.parse(wsUrlWithLang('ws://10.0.0.1:8000/ws', 'SW'));
      expect(uri.queryParameters, {'lang': 'SW'});
      expect(uri.scheme, 'ws');
      expect(uri.host, '10.0.0.1');
      expect(uri.port, 8000);
      expect(uri.path, '/ws');
    });

    test('AC-403 경계 같은 lang 을 두 번 적용해도 결과 문자열이 같다', () {
      const raw = 'ws://10.0.0.1:8000/ws?sessionId=3f1c';
      final once = wsUrlWithLang(raw, 'SW');
      expect(wsUrlWithLang(once, 'SW'), once);
      expect(
        Uri.parse(wsUrlWithLang(once, 'en-US')).queryParameters,
        {'sessionId': '3f1c', 'lang': 'en-US'},
      );
    });
  });

  group('다운링크 재연결', () {
    // AC-404
    test('AC-404 첫 연결과 재연결 모두 sessionId·lang·clientId 를 싣는다', () async {
      final requests = <Uri>[];
      final sockets = <WebSocket>[];
      final server = await _startRecordingServer(requests, sockets);
      final client = WsClient(clientId: () => 'install-1');
      addTearDown(() async {
        await client.close();
        await server.close(force: true);
      });
      final reconnected = Completer<void>();

      await client.connectWithRetry(
        sessionId: 's1',
        webSocketUrl: wsUrlWithLang(
          'ws://127.0.0.1:${server.port}/ws?sessionId=s1',
          'SW',
        ),
        onText: (_) {},
        maxRetries: 12,
        initialBackoff: const Duration(milliseconds: 10),
        onReconnected: () {
          if (!reconnected.isCompleted) reconnected.complete();
        },
      );
      await _waitFor(() => sockets.length == 1);
      await sockets.single.close(1011);
      await reconnected.future.timeout(const Duration(seconds: 5));

      expect(requests, hasLength(2));
      for (final uri in requests) {
        expect(uri.queryParameters, {
          'sessionId': 's1',
          'lang': 'SW',
          'clientId': 'install-1',
        });
      }
    });

    // AC-404 경계: REST base 로 host 를 바꾸는 경로에서도 lang 이 남는다.
    test('AC-404 경계 base host 치환 뒤에도 lang 이 남는다', () async {
      final requests = <Uri>[];
      final server = await _startRecordingServer(requests);
      final client = WsClient(
        baseHttpUrl: 'http://127.0.0.1:${server.port}',
        clientId: () => 'install-1',
      );
      addTearDown(() async {
        await client.close();
        await server.close(force: true);
      });

      await client.connectWithRetry(
        sessionId: 's1',
        webSocketUrl: wsUrlWithLang(
          'ws://backend.invalid/ws?sessionId=s1',
          'en-US',
        ),
        onText: (_) {},
        maxRetries: 12,
      );
      await _waitFor(() => requests.isNotEmpty);

      expect(requests.single.path, '/ws');
      expect(requests.single.queryParameters, {
        'sessionId': 's1',
        'lang': 'en-US',
        'clientId': 'install-1',
      });
    });
  });

  group('업링크', () {
    // AC-405
    test('AC-405 업링크 URL 에는 lang 이 없고 sessionId 만 있다', () async {
      final requests = <Uri>[];
      final server = await _startRecordingServer(requests);
      final nodeWs = NodeWsClient(
        'http://127.0.0.1:1',
        'ws://127.0.0.1:${server.port}/api/mic',
      );
      addTearDown(() async {
        await nodeWs.close();
        await server.close(force: true);
      });

      await nodeWs.connect(sessionId: 's1');
      await _waitFor(() => requests.isNotEmpty);

      expect(requests.single.path, '/api/mic');
      expect(requests.single.queryParameters.containsKey('lang'), isFalse);
      expect(requests.single.queryParameters['sessionId'], 's1');
      expect(requests.single.queryParameters, {'sessionId': 's1'});
    });
  });

  group('ws.connect 진단', () {
    late Directory dir;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('listener_lang');
      installDiagnostics(Diagnostics(directory: dir));
    });

    tearDown(() async {
      resetDiagnostics();
      await dir.delete(recursive: true);
    });

    // AC-406
    test('AC-406 연결 시작 1회에 ws.connect lang=SW 한 줄, 재연결로 늘지 않는다', () async {
      final requests = <Uri>[];
      final sockets = <WebSocket>[];
      final server = await _startRecordingServer(requests, sockets);
      final client = WsClient(clientId: () => 'install-1');
      addTearDown(() async {
        await client.close();
        await server.close(force: true);
      });
      final reconnected = Completer<void>();

      await client.connectWithRetry(
        sessionId: 's1',
        webSocketUrl: wsUrlWithLang(
          'ws://127.0.0.1:${server.port}/ws?sessionId=s1',
          'SW',
        ),
        onText: (_) {},
        maxRetries: 12,
        initialBackoff: const Duration(milliseconds: 10),
        onReconnected: () {
          if (!reconnected.isCompleted) reconnected.complete();
        },
      );
      await _waitFor(() => sockets.length == 1);
      await sockets.single.close(1011);
      await reconnected.future.timeout(const Duration(seconds: 5));
      expect(requests, hasLength(2), reason: '재연결이 실제로 한 번 일어나야 한다');

      final all = await diagnostics!.readAll();
      final lines = all
          .split('\n')
          .where((l) => l.contains(' ws.connect '))
          .toList();
      expect(lines, hasLength(1), reason: all);
      expect(lines.single, contains('lang=SW'));
    });

    test('AC-406 경계 connectWithRetry 를 두 번 부르면 줄도 두 개, 각자의 lang', () async {
      final requests = <Uri>[];
      final server = await _startRecordingServer(requests);
      final client = WsClient(clientId: () => 'install-1');
      addTearDown(() async {
        await client.close();
        await server.close(force: true);
      });

      for (final lang in const ['en-US', 'SW']) {
        await client.connectWithRetry(
          sessionId: 's1',
          webSocketUrl: wsUrlWithLang(
            'ws://127.0.0.1:${server.port}/ws?sessionId=s1',
            lang,
          ),
          onText: (_) {},
          maxRetries: 12,
        );
      }

      final all = await diagnostics!.readAll();
      final lines = all
          .split('\n')
          .where((l) => l.contains(' ws.connect '))
          .toList();
      expect(lines, hasLength(2), reason: all);
      expect(lines[0], contains('lang=en-US'));
      expect(lines[1], contains('lang=SW'));
    });
  });
}

/// Records each upgrade request's URI (same shape as ws_client_test.dart).
Future<HttpServer> _startRecordingServer(
  List<Uri> requests, [
  List<WebSocket>? sockets,
]) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  server.listen((request) async {
    requests.add(request.uri);
    final socket = await WebSocketTransformer.upgrade(request);
    sockets?.add(socket);
    socket.listen((_) {});
  });
  return server;
}

Future<void> _waitFor(
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 5),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) {
      fail('condition not met within $timeout');
    }
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}
