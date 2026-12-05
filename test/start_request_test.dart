import 'dart:async';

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

void main() {
  group('상수', () {
    test('시작 요청 제한은 10초, 문구는 PRD 결정 3 그대로다', () {
      expect(kStartRequestTimeout, const Duration(seconds: 10));
      expect(
        kStartTimeoutMessage,
        'Server is not responding. Please try again.',
      );
      expect(kStartFailedMessage, 'create session failed');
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

    // AC-1
    test('AC-1 그 밖의 실패와 null 은 기존 문구', () {
      for (final Object? error in <Object?>[
        Exception('x'),
        http.ClientException('x'),
        const FormatException(),
        StateError('x'),
        'TimeoutException',
        null,
      ]) {
        expect(
          startFailureMessage(error),
          'create session failed',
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
}
