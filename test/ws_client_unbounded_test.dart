import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mvp/ws_client.dart';

/// Loopback server that can be told to refuse the handshake (HTTP 503), so one
/// port can flip between "network down" and "network back" during a test.
/// Same shape as the one in ws_client_foreground_test.dart.
class _FlakyServer {
  _FlakyServer._(this._server);

  final HttpServer _server;

  /// Every HTTP request that reached the server, refused or upgraded.
  final List<Uri> requests = <Uri>[];
  final List<WebSocket> sockets = <WebSocket>[];
  bool accept = true;

  int get port => _server.port;

  static Future<_FlakyServer> start() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final flaky = _FlakyServer._(server);
    server.listen((request) async {
      flaky.requests.add(request.uri);
      if (!flaky.accept) {
        request.response.statusCode = HttpStatus.serviceUnavailable;
        await request.response.close();
        return;
      }
      final socket = await WebSocketTransformer.upgrade(request);
      flaky.sockets.add(socket);
      socket.listen((_) {});
    });
    return flaky;
  }

  Future<void> close() async {
    for (final socket in sockets) {
      await socket.close();
    }
    await _server.close(force: true);
  }
}

/// Everything the client reports back, so a test can assert on the sequence.
class _Calls {
  final List<int> attempts = <int>[];
  int reconnected = 0;
  int permanentFailures = 0;
  Object? lastFailure;
  int parked = 0;
}

Future<void> _waitFor(
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 10),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) {
      fail('condition not met within $timeout');
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

/// Far longer than the 1ms..5ms backoff used below, so a chain that was going
/// to retry, park or give up has had every chance to.
const Duration _quietWindow = Duration(milliseconds: 500);

const Duration _initialBackoff = Duration(milliseconds: 1);
const Duration _maxBackoff = Duration(milliseconds: 5);

void main() {
  group('wsShouldRetry', () {
    test('AC-201 maxRetries 가 null 이면 몇 번째든 항상 재시도한다', () {
      expect(wsShouldRetry(0, null), isTrue);
      expect(wsShouldRetry(12, null), isTrue);
      expect(wsShouldRetry(1000, null), isTrue);
      expect(wsShouldRetry(6, 6), isFalse);
    });

    test('AC-201 경계: 유한 예산의 경계는 그대로다', () {
      expect(wsShouldRetry(5, 6), isTrue);
      expect(wsShouldRetry(6, 6), isFalse);
      expect(wsShouldRetry(7, 6), isFalse);
      expect(wsShouldRetry(0, 0), isFalse);
    });

    test('AC-201 경계: kWsRetryUnlimited 는 null 이고 int 범위 끝에서도 참이다', () {
      expect(kWsRetryUnlimited, isNull);
      expect(wsShouldRetry(1 << 62, kWsRetryUnlimited), isTrue);
    });
  });

  group('connectWithRetry (무기한)', () {
    late _FlakyServer server;
    late WsClient client;
    late _Calls calls;

    setUp(() async {
      server = await _FlakyServer.start();
      client = WsClient(clientId: () => null);
      calls = _Calls();
    });

    tearDown(() async {
      await client.close();
      await server.close();
    });

    Future<void> connect({required int? maxRetries}) {
      return client.connectWithRetry(
        sessionId: 's1',
        webSocketUrl: 'ws://127.0.0.1:${server.port}/ws?sessionId=s1',
        onText: (_) {},
        maxRetries: maxRetries,
        initialBackoff: _initialBackoff,
        maxBackoff: _maxBackoff,
        onReconnectAttempt: calls.attempts.add,
        onReconnected: () => calls.reconnected++,
        onPermanentFailure: (error) {
          calls.permanentFailures++;
          calls.lastFailure = error;
        },
        onParked: () => calls.parked++,
      );
    }

    /// Connects, then has the network go down: the live socket is dropped and
    /// every reconnect is refused with 503.
    Future<void> connectThenGoOffline({required int? maxRetries}) async {
      await connect(maxRetries: maxRetries);
      await _waitFor(() => server.sockets.length == 1);
      server.accept = false;
      await server.sockets.single.close(1001);
    }

    test('AC-202 무기한이면 12회를 넘겨 15회 이상 재시도하고 포기하지 않는다', () async {
      await connectThenGoOffline(maxRetries: kWsRetryUnlimited);

      await _waitFor(() => calls.attempts.length >= 15);

      expect(calls.permanentFailures, 0);
      expect(calls.attempts.take(15).toList(), List<int>.generate(15, (i) => i + 1));
      expect(calls.reconnected, 0);
      expect(client.isConnected, isFalse);
    });

    test('AC-203 무기한 재시도 13회 이상 뒤 망이 돌아오면 재연결한다', () async {
      await connectThenGoOffline(maxRetries: kWsRetryUnlimited);
      await _waitFor(() => calls.attempts.length >= 13);

      server.accept = true;
      await _waitFor(() => calls.reconnected == 1);

      expect(calls.reconnected, 1);
      expect(calls.permanentFailures, 0);
      expect(client.isConnected, isTrue);
      expect(calls.attempts.length, greaterThanOrEqualTo(13));
    });

    test('AC-204 무기한 재시도 중 close() 하면 시도와 요청이 멈춘다', () async {
      await connectThenGoOffline(maxRetries: kWsRetryUnlimited);
      await _waitFor(() => calls.attempts.length >= 3);

      await client.close();
      // An attempt that was already mid-handshake may still land once.
      await Future<void>.delayed(const Duration(milliseconds: 100));
      final requestsAtClose = server.requests.length;
      final attemptsAtClose = calls.attempts.length;

      await Future<void>.delayed(const Duration(seconds: 1));

      expect(server.requests.length, requestsAtClose);
      expect(calls.attempts.length, attemptsAtClose);
      expect(calls.permanentFailures, 0);
    });

    test('AC-205 무기한이어도 4404 면 바로 포기하고 재시도하지 않는다', () async {
      await connect(maxRetries: kWsRetryUnlimited);
      await _waitFor(() => server.sockets.length == 1);

      await server.sockets.single.close(kWsSessionNotFound);
      await _waitFor(() => calls.permanentFailures == 1);
      await Future<void>.delayed(_quietWindow);

      expect(calls.permanentFailures, 1);
      expect(
        calls.lastFailure,
        isA<WsSessionOver>().having((e) => e.closeCode, 'closeCode', 4404),
      );
      expect(calls.attempts, isEmpty);
      expect(calls.parked, 0);
      expect(server.requests, hasLength(1));
    });

    test('AC-205 경계: 무기한 재시도 도중 서버가 4404 를 주면 그 자리에서 멈춘다', () async {
      // The server comes back but says the session is gone (4404 on the
      // upgraded socket). Only the close code may end an unlimited chain.
      await connectThenGoOffline(maxRetries: kWsRetryUnlimited);
      await _waitFor(() => calls.attempts.length >= 13);

      server.accept = true;
      await _waitFor(() => server.sockets.length == 2);
      final attemptsBefore4404 = calls.attempts.length;
      await server.sockets.last.close(kWsSessionNotFound);
      await _waitFor(() => calls.permanentFailures == 1);
      await Future<void>.delayed(_quietWindow);

      expect(calls.permanentFailures, 1);
      expect(calls.attempts.length, attemptsBefore4404);
    });

    test('4410(세션 종료)이면 바로 포기하고 재시도하지 않는다', () async {
      await connect(maxRetries: kWsRetryUnlimited);
      await _waitFor(() => server.sockets.length == 1);

      await server.sockets.single.close(kWsSessionEnded);
      await _waitFor(() => calls.permanentFailures == 1);
      await Future<void>.delayed(_quietWindow);

      expect(calls.permanentFailures, 1);
      expect(
        calls.lastFailure,
        isA<WsSessionOver>().having((e) => e.closeCode, 'closeCode', 4410),
      );
      expect(calls.attempts, isEmpty);
      expect(calls.parked, 0);
      expect(server.requests, hasLength(1));
    });

    test('AC-206 MIC 예산(kWsMaxRetriesMic=6)은 그대로 6회 뒤 포기한다', () async {
      expect(kWsMaxRetriesMic, 6);

      await connectThenGoOffline(maxRetries: kWsMaxRetriesMic);
      await _waitFor(() => calls.permanentFailures == 1);
      await Future<void>.delayed(_quietWindow);

      expect(calls.attempts, [1, 2, 3, 4, 5, 6]);
      expect(calls.permanentFailures, 1);
      expect(calls.lastFailure, isNot(isA<WsSessionOver>()));
      expect(calls.reconnected, 0);
    });

    test('AC-207 백그라운드에서 끊기면 onParked 1회, 복귀하면 1번부터 재연결', () async {
      await connect(maxRetries: kWsRetryUnlimited);
      await _waitFor(() => server.sockets.length == 1);
      client.setForeground(false);

      await server.sockets.single.close(1001);
      await _waitFor(() => calls.parked == 1);
      await Future<void>.delayed(_quietWindow);

      expect(calls.parked, 1);
      expect(calls.attempts, isEmpty);
      expect(calls.permanentFailures, 0);
      expect(server.requests, hasLength(1));

      client.setForeground(true);
      await _waitFor(() => calls.reconnected == 1);

      expect(calls.attempts, [1]);
      expect(calls.reconnected, 1);
      expect(calls.parked, 1);
      expect(client.isConnected, isTrue);
    });

    test('AC-207 경계: 다시 park 되면 park 마다 onParked 가 한 번씩 온다', () async {
      await connect(maxRetries: kWsRetryUnlimited);
      await _waitFor(() => server.sockets.length == 1);

      client.setForeground(false);
      await server.sockets.single.close(1001);
      await _waitFor(() => calls.parked == 1);
      client.setForeground(true);
      await _waitFor(() => calls.reconnected == 1);
      await _waitFor(() => server.sockets.length == 2);

      client.setForeground(false);
      await server.sockets.last.close(1001);
      await _waitFor(() => calls.parked == 2);
      await Future<void>.delayed(_quietWindow);

      expect(calls.parked, 2);
      expect(calls.attempts, [1]);
    });

    test('AC-207 경계: 무기한 체인은 park 재개 뒤에도 예산 없이 계속된다', () async {
      await connect(maxRetries: kWsRetryUnlimited);
      await _waitFor(() => server.sockets.length == 1);
      client.setForeground(false);
      server.accept = false;
      await server.sockets.single.close(1001);
      await _waitFor(() => calls.parked == 1);

      client.setForeground(true);
      await _waitFor(() => calls.attempts.length >= 15);

      expect(calls.permanentFailures, 0);
      expect(calls.parked, 1);
    });

    test('AC-207 경계: park 중 close() 하면 복귀해도 onParked·시도가 늘지 않는다', () async {
      await connect(maxRetries: kWsRetryUnlimited);
      await _waitFor(() => server.sockets.length == 1);
      client.setForeground(false);
      await server.sockets.single.close(1001);
      await _waitFor(() => calls.parked == 1);

      await client.close();
      client.setForeground(true);
      await Future<void>.delayed(_quietWindow);

      expect(calls.parked, 1);
      expect(calls.attempts, isEmpty);
      expect(server.requests, hasLength(1));
    });

    test('AC-208 foreground 에서 끊기면 소진까지 onParked 는 오지 않는다', () async {
      await connectThenGoOffline(maxRetries: kWsMaxRetriesMic);
      await _waitFor(() => calls.permanentFailures == 1);
      await Future<void>.delayed(_quietWindow);

      expect(calls.parked, 0);
      expect(calls.attempts, [1, 2, 3, 4, 5, 6]);
    });

    test('AC-208 경계: 무기한 foreground 재시도 중에도 onParked 는 오지 않는다', () async {
      await connectThenGoOffline(maxRetries: kWsRetryUnlimited);
      await _waitFor(() => calls.attempts.length >= 15);

      expect(calls.parked, 0);
    });

    test('AC-209 백그라운드에서 4404 로 닫히면 park 하지 않고 포기한다', () async {
      await connect(maxRetries: kWsRetryUnlimited);
      await _waitFor(() => server.sockets.length == 1);
      client.setForeground(false);

      await server.sockets.single.close(kWsSessionNotFound);
      await _waitFor(() => calls.permanentFailures == 1);
      await Future<void>.delayed(_quietWindow);

      expect(calls.parked, 0);
      expect(calls.permanentFailures, 1);
      expect(calls.attempts, isEmpty);

      client.setForeground(true);
      await Future<void>.delayed(_quietWindow);
      expect(calls.attempts, isEmpty);
      expect(server.requests, hasLength(1));
    });

    test('백그라운드에서 4410 으로 닫히면 park 하지 않고 포기한다', () async {
      await connect(maxRetries: kWsRetryUnlimited);
      await _waitFor(() => server.sockets.length == 1);
      client.setForeground(false);

      await server.sockets.single.close(kWsSessionEnded);
      await _waitFor(() => calls.permanentFailures == 1);
      await Future<void>.delayed(_quietWindow);

      expect(calls.parked, 0);
      expect(calls.permanentFailures, 1);
      expect(calls.attempts, isEmpty);

      client.setForeground(true);
      await Future<void>.delayed(_quietWindow);
      expect(calls.attempts, isEmpty);
      expect(server.requests, hasLength(1));
    });
  });
}
