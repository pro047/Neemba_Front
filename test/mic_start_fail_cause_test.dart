import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_audio_capture/flutter_audio_capture.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mvp/api_config.dart';
import 'package:mvp/audio_capture_service.dart';
import 'package:mvp/diagnostics.dart';
import 'package:mvp/mic_client.dart';
import 'package:mvp/mic_permission.dart';
import 'package:mvp/mic_server_tts_service.dart';
import 'package:mvp/mic_translation_tab.dart';
import 'package:mvp/provider/mic_client_provider.dart';
import 'package:mvp/provider/mic_permission_provider.dart';
import 'package:mvp/provider/mic_result_provider.dart';
import 'package:mvp/provider/screen_change_provider.dart';
import 'package:mvp/start_request.dart';
import 'package:mvp/type.dart';

/// AC-19: answers "granted" at once so the Start flow these tests were written
/// for still reaches startMic once the permission gate sits in front of it.
class _GrantedMicPermission implements MicPermissionPlatform {
  const _GrantedMicPermission();

  @override
  Future<Object?> requestMicPermission() async => const {'granted': true};

  @override
  Future<void> openAppSettings() async {}
}

const String _offlineText =
    "You're offline. Check your internet connection and try again.";
const String _unreachableText =
    "Couldn't reach the server. Please try again later.";
const String _serverErrorText =
    "The server couldn't start translation. Please try again later.";
const String _timeoutText = 'Server is not responding. Please try again.';
const String _failedText = "Couldn't start translation. Please try again.";
const String _startPath = '/api/mic/start';
const String _stopPath = '/api/mic/stop';

/// Stands in for the server. Every start POST gets its own Completer that the
/// test settles at the moment it chooses; every stop POST is recorded.
class _FakeServer {
  final List<Completer<http.Response>> starts = <Completer<http.Response>>[];
  final List<String> stopped = <String>[];

  late final MockClient client = MockClient((request) async {
    if (request.url.path == _startPath) {
      final gate = Completer<http.Response>();
      starts.add(gate);
      return gate.future;
    }
    if (request.url.path == _stopPath) {
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      stopped.add(body['sessionId'] as String);
      return http.Response('{}', 200);
    }
    return http.Response('not found', 404);
  });

  void refuse(int index) {
    starts[index].completeError(http.ClientException('Connection refused'));
  }

  void respond(int index, int status, String body) {
    starts[index].complete(http.Response(body, status));
  }

  void respondSession(int index, int status, String sessionId) {
    respond(
      index,
      status,
      jsonEncode({'sessionId': sessionId, 'webSocketUrl': 'ws://x'}),
    );
  }
}

/// Injected device network check with a call counter.
class _Check {
  _Check(this._impl);

  _Check.answer(List<ConnectivityResult> results) : this(() async => results);
  _Check.throws() : this(() async => throw StateError('channel failed'));
  _Check.never()
    : this(() => Completer<List<ConnectivityResult>>().future);

  final Future<List<ConnectivityResult>> Function() _impl;
  int calls = 0;

  Future<List<ConnectivityResult>> call() {
    calls++;
    return _impl();
  }
}

class _FakeAudioCapture extends AudioCaptureService {
  _FakeAudioCapture() : super(FlutterAudioCapture());

  @override
  Future<void> stopCapture() async {}
}

class _FakeMicTts extends MicServerTtsService {
  _FakeMicTts(super.config, {required super.player});

  @override
  Future<void> stop() async {}
}

StateController<AsyncValue<StartSessionResponse?>> _controller() =>
    StateController<AsyncValue<StartSessionResponse?>>(
      const AsyncValue.data(null),
    );

void main() {
  late _FakeServer server;

  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    dotenv.loadFromString(envString: 'HOST=http://127.0.0.1:1');
    // MicServerTtsService builds an AudioPlayer in its constructor; unmocked,
    // the plugin throws after the test body ends and fails the wrong test.
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    for (final name in const [
      'xyz.luan/audioplayers.global',
      'xyz.luan/audioplayers',
    ]) {
      messenger.setMockMethodCallHandler(
        MethodChannel(name),
        (call) async => null,
      );
    }
  });

  setUp(() {
    server = _FakeServer();
  });

  MicClient newClient(_Check check) => MicClient(
    ApiConfig.local(),
    httpClient: server.client,
    checkConnectivity: check.call,
  );

  group('MIC 탭 원인별 문구', () {
    Widget hostFor(MicClient client, Widget child) => ProviderScope(
      overrides: [
        // AC-19
        micPermissionProvider.overrideWithValue(
          MicPermissionGate(const _GrantedMicPermission()),
        ),
        micClientProvider.overrideWithValue(client),
      ],
      child: MaterialApp(home: Scaffold(body: child)),
    );

    Widget tab() => MicTranslationTab(
      audioCapture: _FakeAudioCapture(),
      micTtsService: _FakeMicTts(ApiConfig.local(), player: null),
    );

    Future<ProviderContainer> mountTab(
      WidgetTester tester,
      MicClient client,
    ) async {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(hostFor(client, tab()));
      return ProviderScope.containerOf(
        tester.element(find.byType(MicTranslationTab)),
      );
    }

    Future<void> tapStart(WidgetTester tester) async {
      await tester.tap(find.widgetWithText(ElevatedButton, 'Start'));
      await tester.pump();
    }

    /// Settles the start and lets the SnackBar slide in.
    Future<void> showResult(WidgetTester tester) async {
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 750));
    }

    VoidCallback? startOnPressed(WidgetTester tester) => tester
        .widget<ElevatedButton>(find.widgetWithText(ElevatedButton, 'Start'))
        .onPressed;

    void expectWaitingAndReleased(
      WidgetTester tester,
      ProviderContainer container,
    ) {
      expect(find.text('Starting...'), findsNothing);
      expect(startOnPressed(tester), isNotNull);
      expect(
        container.read(micScreenFlowProvider).value?.status,
        ScreenState.waiting,
      );
      expect(container.read(micResultProvider).value, isNull);
    }

    /// Lets the SnackBar run out so no timer outlives the test.
    Future<void> drain(WidgetTester tester) async {
      await tester.pump(const Duration(seconds: 10));
      await tester.pumpAndSettle();
    }

    // AC-34
    testWidgets('AC-34 연결 거부 + 기기 오프라인([none])이면 오프라인 문구', (tester) async {
      final check = _Check.answer(const [ConnectivityResult.none]);
      final container = await mountTab(tester, newClient(check));
      await tapStart(tester);
      server.refuse(0);
      await showResult(tester);

      expect(find.text(_offlineText), findsOneWidget);
      expect(find.text(_unreachableText), findsNothing);
      expect(find.text(_timeoutText), findsNothing);
      expect(find.text(_failedText), findsNothing);
      expectWaitingAndReleased(tester, container);
      expect(check.calls, 1);
      expect(tester.takeException(), isNull);

      await tester.pump(const Duration(seconds: 11));
      expect(find.text(_timeoutText), findsNothing);
      expect(server.stopped, isEmpty);
      await drain(tester);
    });

    // AC-35
    testWidgets('AC-35 연결 거부 + 기기 온라인([wifi])이면 서버에 닿지 못함 문구', (
      tester,
    ) async {
      final check = _Check.answer(const [ConnectivityResult.wifi]);
      final container = await mountTab(tester, newClient(check));
      await tapStart(tester);
      server.refuse(0);
      await showResult(tester);

      expect(find.text(_unreachableText), findsOneWidget);
      expect(find.text(_offlineText), findsNothing);
      expect(find.text(_failedText), findsNothing);
      expect(find.text(_timeoutText), findsNothing);
      expectWaitingAndReleased(tester, container);
      expect(check.calls, 1);
      expect(server.stopped, isEmpty);
      await drain(tester);
    });

    // AC-35
    testWidgets('AC-35 연결 거부 + 확인 함수가 던지면 서버에 닿지 못함 문구', (tester) async {
      final check = _Check.throws();
      final container = await mountTab(tester, newClient(check));
      await tapStart(tester);
      server.refuse(0);
      await showResult(tester);

      expect(find.text(_unreachableText), findsOneWidget);
      expect(find.text(_offlineText), findsNothing);
      expect(find.text(_failedText), findsNothing);
      expectWaitingAndReleased(tester, container);
      expect(check.calls, 1);
      expect(tester.takeException(), isNull);
      await drain(tester);
    });

    // AC-35
    testWidgets('AC-35 연결 거부 + 확인이 끝나지 않으면 900ms 엔 Starting..., 1초에 unreachable', (
      tester,
    ) async {
      final check = _Check.never();
      final container = await mountTab(tester, newClient(check));
      await tapStart(tester);
      server.refuse(0);
      await tester.pump();

      await tester.pump(const Duration(milliseconds: 900));
      expect(find.text('Starting...'), findsOneWidget);
      expect(find.text(_unreachableText), findsNothing);
      expect(find.text(_failedText), findsNothing);
      expect(find.text(_offlineText), findsNothing);
      expect(check.calls, 1);

      await tester.pump(const Duration(milliseconds: 100));
      await showResult(tester);

      expect(find.text(_unreachableText), findsOneWidget);
      expect(find.text(_offlineText), findsNothing);
      expectWaitingAndReleased(tester, container);
      expect(tester.takeException(), isNull);
      await drain(tester);
    });

    // AC-36
    for (final status in const [500, 404]) {
      testWidgets('AC-36 $status 응답이면 서버 오류 문구, 화면에 숫자 없음, 확인 호출 0회', (
        tester,
      ) async {
        // [none] on purpose: a status reply must never be shown as offline.
        final check = _Check.answer(const [ConnectivityResult.none]);
        final container = await mountTab(tester, newClient(check));
        await tapStart(tester);
        server.respond(
          0,
          status,
          status == 500 ? 'Internal Server Error' : 'Not Found',
        );
        await showResult(tester);

        expect(find.text(_serverErrorText), findsOneWidget);
        expect(find.textContaining('$status'), findsNothing);
        expect(find.text(_offlineText), findsNothing);
        expect(find.text(_failedText), findsNothing);
        expect(find.text(_timeoutText), findsNothing);
        expect(check.calls, 0);
        expectWaitingAndReleased(tester, container);
        expect(server.stopped, isEmpty);
        await drain(tester);
      });
    }

    // AC-37
    testWidgets('AC-37 200 + 비JSON 본문이면 일반 시작 실패 문구, 확인 호출 0회', (
      tester,
    ) async {
      final check = _Check.answer(const [ConnectivityResult.none]);
      final container = await mountTab(tester, newClient(check));
      await tapStart(tester);
      server.respond(0, 200, '<html>not json</html>');
      await showResult(tester);

      expect(find.text(_failedText), findsOneWidget);
      expect(find.text(_serverErrorText), findsNothing);
      expect(find.text(_offlineText), findsNothing);
      expect(find.text(_unreachableText), findsNothing);
      expect(check.calls, 0);
      expectWaitingAndReleased(tester, container);
      expect(server.stopped, isEmpty);
      await drain(tester);
    });

    // AC-34 (boundary: swipe away while the network check is pending)
    testWidgets('AC-34 확인 대기 중 탭을 떠나면 예외 없이 stop 0건, 결과는 분류된 오류', (
      tester,
    ) async {
      final gate = Completer<List<ConnectivityResult>>();
      final check = _Check(() => gate.future);
      final client = newClient(check);
      final container = await mountTab(tester, client);
      await tapStart(tester);
      server.refuse(0);
      await tester.pump();
      expect(check.calls, 1);

      await tester.pumpWidget(hostFor(client, const SizedBox.shrink()));
      await tester.pump();

      gate.complete(const [ConnectivityResult.none]);
      await tester.pump();
      await tester.pumpAndSettle();

      final result = container.read(micResultProvider);
      expect(result.value, isNull);
      expect(result.error, isA<StartConnectionFailure>());
      expect((result.error as StartConnectionFailure).offline, isTrue);
      expect(server.stopped, isEmpty);
      expect(tester.takeException(), isNull);
      await drain(tester);
    });
  });

  group('MicClient.startMic 원인별 오류', () {
    // AC-38
    testWidgets('AC-38 제한 안의 500 + 세션 모양 JSON 은 성공이 아니라 StartHttpStatusException(500)', (
      tester,
    ) async {
      final check = _Check.answer(const [ConnectivityResult.wifi]);
      final controller = _controller();
      unawaited(
        newClient(check).startMic(
          controller,
          sourceLang: 'ko-KR',
          targetLang: 'en',
        ),
      );
      await tester.pump();
      server.respondSession(0, 500, 'should-not-start');
      await tester.pump();

      expect(controller.state.hasError, isTrue);
      expect(
        controller.state.error,
        isA<StartHttpStatusException>().having(
          (e) => e.statusCode,
          'statusCode',
          500,
        ),
      );
      expect(controller.state.value, isNull);
      expect(check.calls, 0);

      await tester.pump(const Duration(seconds: 20));
      expect(server.stopped, isEmpty);
      expect(controller.state.value, isNull);
      expect(tester.takeException(), isNull);
    });

    // AC-39
    testWidgets('AC-39 시간 초과 뒤 404 + 세션 모양 JSON 이 늦게 오면 stop 0건, 오류는 TimeoutException', (
      tester,
    ) async {
      final check = _Check.answer(const [ConnectivityResult.wifi]);
      final controller = _controller();
      unawaited(
        newClient(check).startMic(
          controller,
          sourceLang: 'ko-KR',
          targetLang: 'en',
        ),
      );
      await tester.pump(const Duration(seconds: 10));
      expect(controller.state.error, isA<TimeoutException>());

      await tester.pump(const Duration(seconds: 2));
      server.respondSession(0, 404, 'late-404');
      await tester.pump();
      await tester.pump(const Duration(seconds: 20));

      expect(server.stopped, isEmpty);
      expect(controller.state.error, isA<TimeoutException>());
      expect(controller.state.value, isNull);
      expect(check.calls, 0);
      expect(tester.takeException(), isNull);
    });

    // AC-39 (boundary: a late 2xx is still stopped — unchanged path)
    testWidgets('AC-39 시간 초과 뒤 늦은 201 세션은 여전히 stop 1건', (tester) async {
      final check = _Check.answer(const [ConnectivityResult.wifi]);
      final controller = _controller();
      unawaited(
        newClient(check).startMic(
          controller,
          sourceLang: 'ko-KR',
          targetLang: 'en',
        ),
      );
      await tester.pump(const Duration(seconds: 10));
      server.respondSession(0, 201, 'late-201');
      await tester.pump();
      await tester.pump(const Duration(seconds: 20));

      expect(server.stopped, ['late-201']);
      expect(controller.state.error, isA<TimeoutException>());
    });

    // AC-38 (boundary: timeout keeps priority and skips the device check)
    testWidgets('AC-38 시간 초과는 기기가 오프라인이어도 TimeoutException, 확인 호출 0회', (
      tester,
    ) async {
      final check = _Check.answer(const [ConnectivityResult.none]);
      final controller = _controller();
      unawaited(
        newClient(check).startMic(
          controller,
          sourceLang: 'ko-KR',
          targetLang: 'en',
        ),
      );
      await tester.pump(const Duration(seconds: 10));
      await tester.pump();

      expect(controller.state.error, isA<TimeoutException>());
      expect(check.calls, 0);
    });

    // AC-38 (regression: in-time 200 with a session is still a success)
    testWidgets('AC-38 제한 안의 200 세션은 그대로 성공, 확인 호출 0회', (tester) async {
      final check = _Check.answer(const [ConnectivityResult.none]);
      final controller = _controller();
      unawaited(
        newClient(check).startMic(
          controller,
          sourceLang: 'ko-KR',
          targetLang: 'en',
        ),
      );
      await tester.pump();
      server.respondSession(0, 200, 'mic-ok');
      await tester.pump();

      expect(controller.state.hasError, isFalse);
      expect(controller.state.value?.sessionId, 'mic-ok');
      expect(check.calls, 0);
      await tester.pump(const Duration(seconds: 20));
      expect(server.stopped, isEmpty);
    });

    // AC-38 (boundary: a refused connection reaches the controller wrapped)
    testWidgets('AC-38 제한 안의 연결 거부는 원래 오류를 cause 로 감싼 StartConnectionFailure', (
      tester,
    ) async {
      final check = _Check.answer(const [ConnectivityResult.none]);
      final controller = _controller();
      unawaited(
        newClient(check).startMic(
          controller,
          sourceLang: 'ko-KR',
          targetLang: 'en',
        ),
      );
      await tester.pump();
      server.refuse(0);
      await tester.pump();

      expect(controller.state.hasError, isTrue);
      final error = controller.state.error;
      expect(error, isA<StartConnectionFailure>());
      expect((error as StartConnectionFailure).cause, isA<http.ClientException>());
      expect(error.network, NetworkCheck.offline);
      expect(check.calls, 1);
    });
  });

  group('mic.start.fail 진단 필드', () {
    late Directory dir;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('mic_start_fail_cause');
      installDiagnostics(Diagnostics(directory: dir));
    });

    tearDown(() async {
      resetDiagnostics();
      await dir.delete(recursive: true);
    });

    /// The single `mic.start.fail` line in the log.
    Future<String> failLine() async {
      final all = await diagnostics!.readAll();
      final lines = all
          .split('\n')
          .where((l) => l.contains(' mic.start.fail '))
          .toList();
      expect(lines, hasLength(1), reason: all);
      return lines.single;
    }

    /// A server that answers every start at once.
    http.Client immediate(Future<http.Response> Function() reply) =>
        MockClient((request) {
          if (request.url.path == _startPath) return reply();
          return Future.value(http.Response('{}', 200));
        });

    // AC-40
    test('AC-40 500 이면 mic.start.fail 에 status=500, ep=/api/mic/start', () async {
      final check = _Check.answer(const [ConnectivityResult.none]);
      final client = MicClient(
        ApiConfig.local(),
        httpClient: immediate(
          () async => http.Response('Internal Server Error', 500),
        ),
        checkConnectivity: check.call,
      );

      await client.startMic(
        _controller(),
        sourceLang: 'ko-KR',
        targetLang: 'en',
      );

      final line = await failLine();
      expect(line, contains(' status=500'));
      expect(line, contains(' ep=/api/mic/start'));
      expect(line, contains(' err=StartHttpStatusException'));
      expect(line, isNot(contains(' net=')));
      expect(line, matches(RegExp(r' ms=\d+')));
      expect(check.calls, 0);
    });

    // AC-40
    test('AC-40 연결 거부 + [none] 이면 err=ClientException, net=offline, status 없음', () async {
      final check = _Check.answer(const [ConnectivityResult.none]);
      final client = MicClient(
        ApiConfig.local(),
        httpClient: immediate(
          () async => throw http.ClientException('Connection refused'),
        ),
        checkConnectivity: check.call,
      );

      await client.startMic(
        _controller(),
        sourceLang: 'ko-KR',
        targetLang: 'en',
      );

      final line = await failLine();
      expect(line, contains(' err=ClientException'));
      expect(line, contains(' net=offline'));
      expect(line, isNot(contains(' status=')));
      expect(line, contains(' ep=/api/mic/start'));
      expect(check.calls, 1);
    });

    // AC-40 (boundary: the other two network outcomes are recorded as-is)
    test('AC-40 연결 거부 + [wifi] 는 net=online, 확인이 던지면 net=unknown', () async {
      for (final (check, expected) in [
        (_Check.answer(const [ConnectivityResult.wifi]), 'online'),
        (_Check.throws(), 'unknown'),
      ]) {
        final client = MicClient(
          ApiConfig.local(),
          httpClient: immediate(
            () async => throw http.ClientException('Connection refused'),
          ),
          checkConnectivity: check.call,
        );
        await client.startMic(
          _controller(),
          sourceLang: 'ko-KR',
          targetLang: 'en',
        );
        final all = await diagnostics!.readAll();
        final last = all
            .split('\n')
            .where((l) => l.contains(' mic.start.fail '))
            .last;
        expect(last, contains(' net=$expected'));
        expect(last, isNot(contains(' status=')));
      }
    });
  });
}
