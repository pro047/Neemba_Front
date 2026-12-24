import 'dart:async';
import 'dart:io' show SocketException;

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:mvp/start_request.dart';

/// Runs [awaitWithLateCleanup] and records how it settled, so the test can
/// step the fake clock and look at the outcome without awaiting it.
class _Outcome<T> {
  bool done = false;
  T? value;
  Object? error;
  final List<T> late = <T>[];

  void watch(Future<T> request, {Duration? timeout}) {
    final Future<T> guarded = timeout == null
        ? awaitWithLateCleanup<T>(request, onLateValue: late.add)
        : awaitWithLateCleanup<T>(
            request,
            timeout: timeout,
            onLateValue: late.add,
          );
    guarded.then(
      (v) {
        done = true;
        value = v;
      },
      onError: (Object e) {
        done = true;
        error = e;
      },
    );
  }
}

const String _offlineText =
    "You're offline. Check your internet connection and try again.";
const String _unreachableText =
    "Couldn't reach the server. Please try again later.";
const String _serverErrorText =
    "The server couldn't start translation. Please try again later.";
const String _timeoutText = 'Server is not responding. Please try again.';
const String _failedText = "Couldn't start translation. Please try again.";

/// A connectivity check that answers [results] and counts its calls.
class _Check {
  _Check(this.results);
  final List<ConnectivityResult> results;
  int calls = 0;

  Future<List<ConnectivityResult>> call() async {
    calls++;
    return results;
  }
}

/// Records how [checkNetwork] settled without awaiting it, so the fake clock
/// can be stepped in between.
class _NetOutcome {
  bool done = false;
  NetworkCheck? value;
  Object? error;

  void watch(Future<NetworkCheck> future) {
    future.then(
      (v) {
        done = true;
        value = v;
      },
      onError: (Object e) {
        done = true;
        error = e;
      },
    );
  }
}

void main() {
  group('상수', () {
    test('시작 요청 제한은 10초, 문구는 PRD 결정 3 그대로다', () {
      expect(kStartRequestTimeout, const Duration(seconds: 10));
      expect(
        kStartTimeoutMessage,
        'Server is not responding. Please try again.',
      );
      expect(kStartFailedMessage, "Couldn't start translation. Please try again.");
    });
  });

  group('startFailureMessage', () {
    // AC-1
    test('AC-1 TimeoutException 이면 시간 초과 전용 문구', () {
      expect(
        startFailureMessage(TimeoutException('x')),
        'Server is not responding. Please try again.',
      );
      expect(
        startFailureMessage(
          TimeoutException('start', const Duration(seconds: 10)),
        ),
        'Server is not responding. Please try again.',
      );
    });

    // AC-1 (http.ClientException moved to AC-21: it is now "unreachable")
    test('AC-1 그 밖의 실패와 null 은 기존 문구', () {
      for (final Object? error in <Object?>[
        Exception('x'),
        const FormatException(),
        StateError('x'),
        'TimeoutException',
        null,
      ]) {
        expect(
          startFailureMessage(error),
          "Couldn't start translation. Please try again.",
          reason: 'error=$error',
        );
      }
    });
  });

  group('awaitWithLateCleanup', () {
    // AC-2
    testWidgets('AC-2 9초에 값으로 끝나면 그 값을 돌려주고 늦은 콜백은 없다', (tester) async {
      final request = Completer<String>();
      final outcome = _Outcome<String>()..watch(request.future);

      await tester.pump(const Duration(seconds: 9));
      expect(outcome.done, isFalse);
      request.complete('on-time');
      await tester.pump();

      expect(outcome.done, isTrue);
      expect(outcome.value, 'on-time');
      expect(outcome.error, isNull);

      await tester.pump(const Duration(seconds: 20));
      expect(outcome.late, isEmpty);
      expect(outcome.value, 'on-time');
    });

    // AC-2 (boundary: an in-time failure is the caller's, not a late one)
    testWidgets('AC-2 제한 안에 에러로 끝나면 그 에러를 그대로 던지고 늦은 콜백은 없다', (
      tester,
    ) async {
      final request = Completer<String>();
      final outcome = _Outcome<String>()..watch(request.future);

      await tester.pump(const Duration(seconds: 3));
      request.completeError(http.ClientException('refused'));
      await tester.pump();

      expect(outcome.done, isTrue);
      expect(outcome.error, isA<http.ClientException>());
      expect(outcome.error, isNot(isA<TimeoutException>()));

      await tester.pump(const Duration(seconds: 20));
      expect(outcome.late, isEmpty);
      expect(tester.takeException(), isNull);
    });

    // AC-3
    testWidgets('AC-3 끝나지 않으면 9.9초엔 미완료, 10초에 TimeoutException', (
      tester,
    ) async {
      final request = Completer<String>();
      final outcome = _Outcome<String>()..watch(request.future);

      await tester.pump(const Duration(milliseconds: 9900));
      expect(outcome.done, isFalse);

      await tester.pump(const Duration(milliseconds: 100));
      expect(outcome.done, isTrue);
      expect(outcome.error, isA<TimeoutException>());
      expect(outcome.late, isEmpty);
    });

    // AC-3
    testWidgets('AC-3 시간 초과 뒤 값이 오면 onLateValue 가 그 값으로 정확히 1번', (
      tester,
    ) async {
      final request = Completer<String>();
      final outcome = _Outcome<String>()..watch(request.future);

      await tester.pump(const Duration(seconds: 10));
      expect(outcome.error, isA<TimeoutException>());

      await tester.pump(const Duration(seconds: 5));
      request.complete('late-1');
      await tester.pump();
      await tester.pump(const Duration(seconds: 30));

      expect(outcome.late, ['late-1']);
      // The caller already got its TimeoutException; the late value must not
      // rewrite that outcome.
      expect(outcome.value, isNull);
      expect(outcome.error, isA<TimeoutException>());
      expect(tester.takeException(), isNull);
    });

    // AC-3
    testWidgets('AC-3 시간 초과 뒤 에러가 오면 onLateValue 0번, 잡히지 않은 에러 없음', (
      tester,
    ) async {
      final request = Completer<String>();
      final outcome = _Outcome<String>()..watch(request.future);

      await tester.pump(const Duration(seconds: 10));
      expect(outcome.error, isA<TimeoutException>());

      request.completeError(http.ClientException('late failure'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 30));

      expect(outcome.late, isEmpty);
      expect(tester.takeException(), isNull);
    });

    // AC-3 (the timeout argument is honoured, not hard-wired to 10s)
    testWidgets('AC-3 timeout 인자를 주면 그 시간에 끊는다', (tester) async {
      final request = Completer<int>();
      final outcome = _Outcome<int>()
        ..watch(request.future, timeout: const Duration(seconds: 2));

      await tester.pump(const Duration(milliseconds: 1999));
      expect(outcome.done, isFalse);
      await tester.pump(const Duration(milliseconds: 1));
      expect(outcome.error, isA<TimeoutException>());

      request.complete(42);
      await tester.pump();
      expect(outcome.late, [42]);
    });

    // AC-3 (two independent calls do not share late callbacks)
    testWidgets('AC-3 두 요청이 동시에 시간 초과되면 각자 자기 값만 받는다', (tester) async {
      final first = Completer<String>();
      final second = Completer<String>();
      final a = _Outcome<String>()..watch(first.future);
      await tester.pump(const Duration(seconds: 1));
      final b = _Outcome<String>()..watch(second.future);

      await tester.pump(const Duration(seconds: 10));
      expect(a.error, isA<TimeoutException>());
      expect(b.error, isA<TimeoutException>());

      second.complete('b-late');
      await tester.pump();
      first.complete('a-late');
      await tester.pump();

      expect(a.late, ['a-late']);
      expect(b.late, ['b-late']);
    });
  });

  group('원인별 문구 (start-fail-cause)', () {
    // AC-21
    test('AC-21 다섯 문구 상수가 PRD 원문과 글자까지 같다', () {
      expect(kStartOfflineMessage, _offlineText);
      expect(kStartUnreachableMessage, _unreachableText);
      expect(kStartServerErrorMessage, _serverErrorText);
      expect(kStartTimeoutMessage, _timeoutText);
      expect(kStartFailedMessage, _failedText);
      expect(kConnectivityCheckTimeout, const Duration(seconds: 1));
    });

    // AC-21
    test('AC-21 분류된 연결 실패: offline 이면 offline 문구, online·unknown 이면 unreachable', () {
      final cause = http.ClientException('Connection refused');
      expect(
        startFailureMessage(
          StartConnectionFailure(cause, network: NetworkCheck.offline),
        ),
        _offlineText,
      );
      expect(
        startFailureMessage(
          StartConnectionFailure(cause, network: NetworkCheck.online),
        ),
        _unreachableText,
      );
      expect(
        startFailureMessage(
          StartConnectionFailure(cause, network: NetworkCheck.unknown),
        ),
        _unreachableText,
      );
    });

    // AC-21
    test('AC-21 분류 안 된 ClientException·SocketException 은 unreachable', () {
      expect(
        startFailureMessage(http.ClientException('x')),
        _unreachableText,
      );
      expect(startFailureMessage(const SocketException('x')), _unreachableText);
    });

    // AC-21
    test('AC-21 4xx·5xx 상태 코드는 server 문구이고 숫자가 없다', () {
      for (final code in const [400, 404, 500, 503, 599]) {
        expect(
          startFailureMessage(StartHttpStatusException(code)),
          _serverErrorText,
          reason: 'status=$code',
        );
      }
      final text = startFailureMessage(const StartHttpStatusException(500));
      expect(text.contains('500'), isFalse);
      expect(RegExp(r'\d').hasMatch(text), isFalse);
    });

    // AC-21
    test('AC-21 4xx·5xx 밖의 상태 코드(302·199·600)는 일반 시작 실패 문구', () {
      for (final code in const [302, 199, 600]) {
        expect(
          startFailureMessage(StartHttpStatusException(code)),
          _failedText,
          reason: 'status=$code',
        );
      }
    });

    // AC-21
    test('AC-21 시간 초과는 시간 초과 문구, 그 밖(Format·State·null)은 일반 시작 실패 문구', () {
      expect(startFailureMessage(TimeoutException('x')), _timeoutText);
      for (final Object? error in <Object?>[
        const FormatException('bad json'),
        StateError('x'),
        null,
      ]) {
        expect(startFailureMessage(error), _failedText, reason: 'error=$error');
      }
    });

    // AC-21 (boundary: the wrapper's own getters)
    test('AC-21 StartHttpStatusException.isServerError 는 400..599 만, toString 은 코드 포함', () {
      expect(const StartHttpStatusException(399).isServerError, isFalse);
      expect(const StartHttpStatusException(400).isServerError, isTrue);
      expect(const StartHttpStatusException(599).isServerError, isTrue);
      expect(const StartHttpStatusException(600).isServerError, isFalse);
      expect(const StartHttpStatusException(200).isServerError, isFalse);
      expect(
        const StartHttpStatusException(503).toString(),
        'StartHttpStatusException: 503',
      );
      final cause = http.ClientException('x');
      expect(
        StartConnectionFailure(cause, network: NetworkCheck.offline).offline,
        isTrue,
      );
      expect(
        StartConnectionFailure(cause, network: NetworkCheck.online).offline,
        isFalse,
      );
      expect(
        StartConnectionFailure(cause, network: NetworkCheck.unknown).offline,
        isFalse,
      );
    });

    // AC-22
    test('AC-22 ensureStartStatusOk: 200·201·299 는 통과', () {
      for (final code in const [200, 201, 299]) {
        expect(() => ensureStartStatusOk(code), returnsNormally,
            reason: 'status=$code');
      }
    });

    // AC-22
    test('AC-22 ensureStartStatusOk: 199·300·400·500 은 같은 코드의 StartHttpStatusException', () {
      for (final code in const [199, 300, 400, 500]) {
        expect(
          () => ensureStartStatusOk(code),
          throwsA(
            isA<StartHttpStatusException>().having(
              (e) => e.statusCode,
              'statusCode',
              code,
            ),
          ),
          reason: 'status=$code',
        );
      }
    });

    // AC-23
    test('AC-23 isOfflineResult: [none] 만 true', () {
      expect(isOfflineResult(const [ConnectivityResult.none]), isTrue);
      expect(isOfflineResult(const [ConnectivityResult.wifi]), isFalse);
      expect(isOfflineResult(const [ConnectivityResult.mobile]), isFalse);
      expect(isOfflineResult(const [ConnectivityResult.vpn]), isFalse);
      expect(isOfflineResult(const <ConnectivityResult>[]), isFalse);
    });

    // AC-23 (boundary: "every element is none", not "contains none")
    test('AC-23 isOfflineResult: none 이 여러 개면 true, 다른 값과 섞이면 false', () {
      expect(
        isOfflineResult(
          const [ConnectivityResult.none, ConnectivityResult.none],
        ),
        isTrue,
      );
      expect(
        isOfflineResult(
          const [ConnectivityResult.none, ConnectivityResult.wifi],
        ),
        isFalse,
      );
    });

    // AC-24
    testWidgets('AC-24 checkNetwork: [none] offline, [wifi]·[] online', (
      tester,
    ) async {
      final offline = _NetOutcome()
        ..watch(checkNetwork(_Check(const [ConnectivityResult.none]).call));
      final wifi = _NetOutcome()
        ..watch(checkNetwork(_Check(const [ConnectivityResult.wifi]).call));
      final empty = _NetOutcome()
        ..watch(checkNetwork(_Check(const <ConnectivityResult>[]).call));
      await tester.pump();

      expect(offline.value, NetworkCheck.offline);
      expect(wifi.value, NetworkCheck.online);
      expect(empty.value, NetworkCheck.online);
      expect(offline.error, isNull);
      expect(tester.takeException(), isNull);
    });

    // AC-24
    testWidgets('AC-24 checkNetwork: 비동기로 던지면 unknown', (tester) async {
      final outcome = _NetOutcome()
        ..watch(
          checkNetwork(() async => throw StateError('channel failed')),
        );
      await tester.pump();

      expect(outcome.done, isTrue);
      expect(outcome.value, NetworkCheck.unknown);
      expect(outcome.error, isNull);
      expect(tester.takeException(), isNull);
    });

    // AC-24
    testWidgets('AC-24 checkNetwork: Future 를 돌려주기 전에 동기로 던져도 unknown', (
      tester,
    ) async {
      Future<List<ConnectivityResult>> syncThrow() =>
          throw StateError('sync');
      final outcome = _NetOutcome();
      // checkNetwork itself must not throw synchronously either.
      expect(() => outcome.watch(checkNetwork(syncThrow)), returnsNormally);
      await tester.pump();

      expect(outcome.done, isTrue);
      expect(outcome.value, NetworkCheck.unknown);
      expect(outcome.error, isNull);
      expect(tester.takeException(), isNull);
    });

    // AC-24
    testWidgets('AC-24 checkNetwork: 끝나지 않으면 999ms 엔 미완료, 1000ms 에 unknown', (
      tester,
    ) async {
      final never = Completer<List<ConnectivityResult>>();
      final outcome = _NetOutcome()..watch(checkNetwork(() => never.future));

      await tester.pump(const Duration(milliseconds: 999));
      expect(outcome.done, isFalse);

      await tester.pump(const Duration(milliseconds: 1));
      expect(outcome.done, isTrue);
      expect(outcome.value, NetworkCheck.unknown);
      expect(outcome.error, isNull);
      expect(tester.takeException(), isNull);
    });

    // AC-24 (the timeout argument is honoured, not hard-wired to 1s)
    testWidgets('AC-24 checkNetwork: timeout 인자를 주면 그 시간에 unknown', (
      tester,
    ) async {
      final never = Completer<List<ConnectivityResult>>();
      final outcome = _NetOutcome()
        ..watch(
          checkNetwork(
            () => never.future,
            timeout: const Duration(milliseconds: 300),
          ),
        );

      await tester.pump(const Duration(milliseconds: 299));
      expect(outcome.done, isFalse);
      await tester.pump(const Duration(milliseconds: 1));
      expect(outcome.value, NetworkCheck.unknown);

      // A reply after the deadline changes nothing and raises nothing.
      never.complete(const [ConnectivityResult.none]);
      await tester.pump();
      expect(outcome.value, NetworkCheck.unknown);
      expect(tester.takeException(), isNull);
    });

    // AC-25
    test('AC-25 classifyStartError: ClientException + [none] 이면 같은 cause 를 감싼 offline', () async {
      final check = _Check(const [ConnectivityResult.none]);
      final cause = http.ClientException('Connection refused');

      final classified = await classifyStartError(cause, check.call);

      expect(classified, isA<StartConnectionFailure>());
      final failure = classified as StartConnectionFailure;
      expect(identical(failure.cause, cause), isTrue);
      expect(failure.network, NetworkCheck.offline);
      expect(failure.offline, isTrue);
      expect(check.calls, 1);
    });

    // AC-25
    test('AC-25 classifyStartError: ClientException + [wifi] 이면 online', () async {
      final check = _Check(const [ConnectivityResult.wifi]);
      final cause = http.ClientException('Connection refused');

      final classified = await classifyStartError(cause, check.call);

      expect(classified, isA<StartConnectionFailure>());
      final failure = classified as StartConnectionFailure;
      expect(identical(failure.cause, cause), isTrue);
      expect(failure.network, NetworkCheck.online);
      expect(failure.offline, isFalse);
      expect(check.calls, 1);
    });

    // AC-25 (boundary: dart:io SocketException is also a connection failure)
    test('AC-25 classifyStartError: SocketException 도 연결 실패로 감싼다', () async {
      final check = _Check(const [ConnectivityResult.none]);
      const cause = SocketException('Failed host lookup');

      final classified = await classifyStartError(cause, check.call);

      expect(classified, isA<StartConnectionFailure>());
      expect(
        identical((classified as StartConnectionFailure).cause, cause),
        isTrue,
      );
      expect(classified.network, NetworkCheck.offline);
      expect(check.calls, 1);
    });

    // AC-25
    test('AC-25 classifyStartError: 연결 실패가 아니면 같은 객체 그대로, 확인 호출 0회', () async {
      final check = _Check(const [ConnectivityResult.none]);
      for (final Object error in <Object>[
        TimeoutException('start request timed out'),
        const StartHttpStatusException(500),
        const FormatException('bad json'),
      ]) {
        final classified = await classifyStartError(error, check.call);
        expect(identical(classified, error), isTrue, reason: 'error=$error');
      }
      expect(check.calls, 0);
    });

    // AC-25
    test('AC-25 classifyStartError: 확인 함수가 던져도 던지지 않고 unknown 으로 감싼다', () async {
      final cause = http.ClientException('Connection refused');

      final asyncThrow = await classifyStartError(
        cause,
        () async => throw StateError('channel failed'),
      );
      expect(asyncThrow, isA<StartConnectionFailure>());
      expect((asyncThrow as StartConnectionFailure).network, NetworkCheck.unknown);
      expect(identical(asyncThrow.cause, cause), isTrue);

      Future<List<ConnectivityResult>> syncThrow() =>
          throw StateError('sync');
      final syncResult = await classifyStartError(cause, syncThrow);
      expect(syncResult, isA<StartConnectionFailure>());
      expect(
        (syncResult as StartConnectionFailure).network,
        NetworkCheck.unknown,
      );
    });

    // AC-25 (the predicate classifyStartError branches on)
    test('AC-25 isConnectionFailure: ClientException·SocketException 만 true', () {
      expect(isConnectionFailure(http.ClientException('x')), isTrue);
      expect(isConnectionFailure(const SocketException('x')), isTrue);
      expect(isConnectionFailure(TimeoutException('x')), isFalse);
      expect(
        isConnectionFailure(const StartHttpStatusException(500)),
        isFalse,
      );
      expect(isConnectionFailure(const FormatException('x')), isFalse);
      expect(isConnectionFailure(null), isFalse);
    });

    // AC-26
    test('AC-26 startFailureDiagFields: 상태 코드는 err·status, net 없음', () {
      expect(
        startFailureDiagFields(const StartHttpStatusException(500)),
        equals(<String, Object?>{
          'err': 'StartHttpStatusException',
          'status': 500,
        }),
      );
    });

    // AC-26
    test('AC-26 startFailureDiagFields: 연결 실패는 cause 의 타입과 net, status 없음', () {
      expect(
        startFailureDiagFields(
          StartConnectionFailure(
            http.ClientException('x'),
            network: NetworkCheck.offline,
          ),
        ),
        equals(<String, Object?>{'err': 'ClientException', 'net': 'offline'}),
      );
      expect(
        startFailureDiagFields(
          StartConnectionFailure(
            http.ClientException('x'),
            network: NetworkCheck.online,
          ),
        ),
        equals(<String, Object?>{'err': 'ClientException', 'net': 'online'}),
      );
      expect(
        startFailureDiagFields(
          StartConnectionFailure(
            http.ClientException('x'),
            network: NetworkCheck.unknown,
          ),
        ),
        equals(<String, Object?>{'err': 'ClientException', 'net': 'unknown'}),
      );
    });

    // AC-26
    test('AC-26 startFailureDiagFields: 시간 초과·그 밖은 err 만', () {
      expect(
        startFailureDiagFields(TimeoutException('x')),
        equals(<String, Object?>{'err': 'TimeoutException: x'}),
      );
      expect(
        startFailureDiagFields(const FormatException('bad json')),
        equals(<String, Object?>{'err': 'FormatException'}),
      );
      // Unclassified connection failure: no device check was taken, so no net.
      expect(
        startFailureDiagFields(http.ClientException('x')),
        equals(<String, Object?>{'err': 'ClientException'}),
      );
    });
  });
}
