import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mvp/ws_client.dart';

/// Loopback server that can be told to refuse the handshake (HTTP 503), so one
/// port can flip between "network down" and "network back" during a test.
class _FlakyServer {
  _FlakyServer._(this._server);

  final HttpServer _server;

  /// Every HTTP request that reached the server, refused or upgraded. A new
  /// entry here is a reconnect attempt, whatever its outcome.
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

/// Far longer than any budget used below (10ms+20ms, 50ms+100ms), so a chain
/// that was going to retry or give up has had every chance to.
const Duration _quietWindow = Duration(seconds: 1);

void main() {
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

  String urlFor(String sessionId) =>
      'ws://127.0.0.1:${server.port}/ws?sessionId=$sessionId';

  Future<void> connect({
    String sessionId = 's1',
    required int maxRetries,
    required Duration initialBackoff,
    void Function(String)? onText,
    void Function(int attempt)? onAttempt,
  }) {
    return client.connectWithRetry(
      sessionId: sessionId,
      webSocketUrl: urlFor(sessionId),
      onText: onText ?? (_) {},
      maxRetries: maxRetries,
      initialBackoff: initialBackoff,
      onReconnectAttempt: (attempt) {
        calls.attempts.add(attempt);
        onAttempt?.call(attempt);
      },
      onReconnected: () => calls.reconnected++,
      onPermanentFailure: (_) => calls.permanentFailures++,
    );
  }

  /// Connects, goes to the background, and has the server drop the socket the
  /// way the OS does ~18s after the screen turns off.
  Future<void> connectThenParkInBackground() async {
    await connect(
      maxRetries: 2,
      initialBackoff: const Duration(milliseconds: 10),
    );
    await _waitFor(() => server.sockets.length == 1);
    client.setForeground(false);
    await server.sockets.single.close(1001);
    await _waitFor(() => !client.isConnected);
  }

  test('AC-4 백그라운드에서 끊기면 예산을 쓰지 않고 멈춰 있다', () async {
    await connect(
      maxRetries: 2,
      initialBackoff: const Duration(milliseconds: 10),
    );
    await _waitFor(() => server.sockets.length == 1);
    expect(client.isConnected, isTrue);

    client.setForeground(false);
    await server.sockets.single.close(1001);
    await Future<void>.delayed(_quietWindow);

    expect(calls.attempts, isEmpty);
    expect(calls.permanentFailures, 0);
    expect(server.requests, hasLength(1), reason: '재접속 시도가 없어야 한다');
    expect(client.isConnected, isFalse);
  });

  test('AC-5 foreground로 돌아오면 같은 세션으로 재연결한다', () async {
    await connectThenParkInBackground();
    await Future<void>.delayed(_quietWindow);
    expect(server.requests, hasLength(1));

    client.setForeground(true);
    await _waitFor(() => calls.reconnected == 1);

    expect(server.requests, hasLength(2));
    expect(server.requests[1].queryParameters['sessionId'], 's1');
    expect(calls.attempts, [1]);
    expect(calls.reconnected, 1);
    expect(calls.permanentFailures, 0);
    expect(client.isConnected, isTrue);
  });

  test('AC-6 재개는 새 예산으로 1번부터 센다', () async {
    await connect(
      maxRetries: 12,
      initialBackoff: const Duration(milliseconds: 50),
      onAttempt: (attempt) {
        // Screen goes off while retry #2 is asleep in its backoff.
        if (attempt == 2) client.setForeground(false);
      },
    );
    await _waitFor(() => server.sockets.length == 1);
    server.accept = false;
    await server.sockets.single.close(1001);

    await _waitFor(() => calls.attempts.length == 2);
    await Future<void>.delayed(_quietWindow);
    expect(calls.attempts, [1, 2], reason: '2번째 시도가 실패한 뒤 park되어야 한다');
    // First connect + the two refused retries.
    expect(server.requests, hasLength(3));
    expect(calls.permanentFailures, 0);

    server.accept = true;
    client.setForeground(true);
    await _waitFor(() => calls.reconnected == 1);

    expect(calls.attempts, [1, 2, 1]);
    expect(calls.reconnected, 1);
    expect(calls.permanentFailures, 0);
    expect(client.isConnected, isTrue);
  });

  test('AC-7 park 중 close()하면 foreground가 돼도 깨어나지 않는다', () async {
    await connectThenParkInBackground();

    await client.close();
    client.setForeground(true);
    await Future<void>.delayed(_quietWindow);

    expect(server.requests, hasLength(1));
    expect(calls.attempts, isEmpty);
    expect(calls.reconnected, 0);
    expect(client.isConnected, isFalse);
  });

  test('AC-8 park 중 새 세션을 시작하면 옛 사슬은 깨어나지 않는다', () async {
    final staleTexts = <String>[];
    final freshTexts = <String>[];
    await connect(
      sessionId: 'stale',
      maxRetries: 2,
      initialBackoff: const Duration(milliseconds: 10),
      onText: staleTexts.add,
    );
    await _waitFor(() => server.sockets.length == 1);
    client.setForeground(false);
    await server.sockets.single.close(1001);
    await _waitFor(() => !client.isConnected);

    await client.connectWithRetry(
      sessionId: 'fresh',
      webSocketUrl: urlFor('fresh'),
      onText: freshTexts.add,
      maxRetries: 2,
      initialBackoff: const Duration(milliseconds: 10),
    );
    client.setForeground(true);
    await Future<void>.delayed(_quietWindow);

    expect(server.requests, hasLength(2), reason: '옛 첫 접속 + fresh');
    expect(server.requests[1].queryParameters['sessionId'], 'fresh');
    for (final socket in server.sockets) {
      if (socket.closeCode == null) socket.add('hello');
    }
    await _waitFor(() => freshTexts.isNotEmpty || staleTexts.isNotEmpty);

    expect(freshTexts, ['hello']);
    expect(staleTexts, isEmpty);
    expect(calls.attempts, isEmpty);
  });

  test('AC-9 setForeground를 부르지 않으면 지금처럼 예산을 쓰고 포기한다', () async {
    await connect(
      maxRetries: 2,
      initialBackoff: const Duration(milliseconds: 10),
    );
    await _waitFor(() => server.sockets.length == 1);
    server.accept = false;
    await server.sockets.single.close(1001);

    await _waitFor(() => calls.permanentFailures == 1);

    expect(calls.attempts, [1, 2]);
    expect(calls.permanentFailures, 1);
    expect(calls.reconnected, 0);
  });

  test('AC-10 연결이 살아 있을 때 foreground 전환은 재접속을 만들지 않는다', () async {
    await connect(
      maxRetries: 2,
      initialBackoff: const Duration(milliseconds: 10),
    );
    await _waitFor(() => server.sockets.length == 1);

    client.setForeground(true);
    client.setForeground(true);
    client.setForeground(true);
    client.setForeground(false);
    client.setForeground(true);
    await Future<void>.delayed(_quietWindow);

    expect(server.requests, hasLength(1));
    expect(calls.attempts, isEmpty);
    expect(calls.reconnected, 0);
    expect(client.isConnected, isTrue);
  });

  group('경계', () {
    test('4404는 백그라운드에서도 park하지 않고 바로 포기한다', () async {
      await connect(
        maxRetries: 2,
        initialBackoff: const Duration(milliseconds: 10),
      );
      await _waitFor(() => server.sockets.length == 1);
      client.setForeground(false);
      await server.sockets.single.close(kWsSessionNotFound);

      await _waitFor(() => calls.permanentFailures == 1);
      expect(calls.attempts, isEmpty);

      // Nothing was parked, so coming back must not resurrect a dead session.
      client.setForeground(true);
      await Future<void>.delayed(_quietWindow);
      expect(server.requests, hasLength(1));
      expect(calls.attempts, isEmpty);
      expect(calls.permanentFailures, 1);
    });

    test('park 중 setForeground(true)를 여러 번 불러도 재개는 한 번이다', () async {
      await connectThenParkInBackground();

      client.setForeground(true);
      client.setForeground(true);
      client.setForeground(true);
      await _waitFor(() => calls.reconnected == 1);
      await Future<void>.delayed(_quietWindow);

      expect(server.requests, hasLength(2));
      expect(calls.attempts, [1]);
      expect(calls.reconnected, 1);
    });

    test('park 중 다시 setForeground(false)를 불러도 예산을 쓰지 않는다', () async {
      await connectThenParkInBackground();

      client.setForeground(false);
      await Future<void>.delayed(_quietWindow);

      expect(server.requests, hasLength(1));
      expect(calls.attempts, isEmpty);
      expect(calls.permanentFailures, 0);
    });

    test('재개 후 다시 끊기면 새 예산을 모두 쓰고 나서야 포기한다', () async {
      await connectThenParkInBackground();
      server.accept = false;

      client.setForeground(true);
      await _waitFor(() => calls.permanentFailures == 1);

      // maxRetries is 2: the resumed chain gets both, not what was left over.
      expect(calls.attempts, [1, 2]);
      expect(server.requests, hasLength(3));
    });

    test('isConnected는 연결 전·close 후에 거짓이다', () async {
      expect(client.isConnected, isFalse);

      await connect(
        maxRetries: 2,
        initialBackoff: const Duration(milliseconds: 10),
      );
      await _waitFor(() => server.sockets.length == 1);
      expect(client.isConnected, isTrue);

      await client.close();
      expect(client.isConnected, isFalse);
    });

    test('첫 연결이 실패하면 isConnected는 거짓이다', () async {
      server.accept = false;

      await expectLater(
        connect(
          maxRetries: 2,
          initialBackoff: const Duration(milliseconds: 10),
        ),
        throwsA(anything),
      );

      expect(client.isConnected, isFalse);
    });
  });
}
