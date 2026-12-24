import 'dart:async';
import 'dart:convert';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mvp/api_config.dart';
import 'package:mvp/mic_server_tts_service.dart';
import 'package:mvp/provider/rest_client_provider.dart';
import 'package:mvp/provider/result_provider.dart';
import 'package:mvp/provider/screen_change_provider.dart';
import 'package:mvp/rest_client.dart';
import 'package:mvp/rtmp_translation_tab.dart';
import 'package:mvp/start_request.dart';
import 'package:mvp/type.dart';

const String _timeoutText = 'Server is not responding. Please try again.';
const String _failedText = "Couldn't start translation. Please try again.";
const String _unreachableText =
    "Couldn't reach the server. Please try again later.";
const String _serverErrorText =
    "The server couldn't start translation. Please try again later.";
const String _startPath = '/api/sessions/start';
const String _stopPath = '/api/sessions/stop';

/// Stands in for the server. Every start POST gets its own Completer that the
/// test settles at the moment it chooses on the fake clock; every stop POST is
/// recorded by the sessionId in its body.
class _FakeServer {
  final List<Completer<http.Response>> starts = <Completer<http.Response>>[];
  final List<String> stopped = <String>[];
  bool stopFails = false;

  late final MockClient client = MockClient((request) async {
    if (request.url.path == _startPath) {
      final gate = Completer<http.Response>();
      starts.add(gate);
      return gate.future;
    }
    if (request.url.path == _stopPath) {
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      stopped.add(body['sessionId'] as String);
      if (stopFails) {
        throw http.ClientException('offline');
      }
      return http.Response('{}', 200);
    }
    return http.Response('not found', 404);
  });

  void succeed(int index, String sessionId) {
    starts[index].complete(
      http.Response(
        jsonEncode({'sessionId': sessionId, 'webSocketUrl': 'ws://x'}),
        200,
      ),
    );
  }

  void refuse(int index) {
    starts[index].completeError(http.ClientException('Connection refused'));
  }

  void serverError(int index) {
    starts[index].complete(http.Response('Internal Server Error', 500));
  }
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
    // TextToSpeechService configures the plugin from its constructor.
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('flutter_tts'),
          (call) async => null,
        );
    // MicServerTtsService builds a real AudioPlayer, whose constructor talks to
    // these channels. Unmocked, the error lands after the body ends.
    for (final name in const [
      'xyz.luan/audioplayers.global',
      'xyz.luan/audioplayers',
    ]) {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(MethodChannel(name), (call) async => null);
    }
  });

  setUp(() {
    server = _FakeServer();
  });

  // The device check is injected so no test reaches the real plugin channel;
  // [wifi] keeps a refused connection on the "unreachable" path.
  RestClient newClient() => RestClient(
    ApiConfig.local(),
    httpClient: server.client,
    checkConnectivity: () async => const [ConnectivityResult.wifi],
  );

  group('RestClient.startSession', () {
    // AC-4
    testWidgets('AC-4 응답이 없으면 9.9초엔 로딩, 10초에 TimeoutException', (tester) async {
      final controller = _controller();
      unawaited(
        newClient().startSession(
          controller,
          sourceLang: 'ko',
          targetLang: 'en',
        ),
      );

      await tester.pump(const Duration(milliseconds: 9900));
      expect(controller.state.isLoading, isTrue);
      expect(server.starts, hasLength(1));

      await tester.pump(const Duration(milliseconds: 100));
      expect(controller.state.isLoading, isFalse);
      expect(controller.state.hasError, isTrue);
      expect(controller.state.error, isA<TimeoutException>());
      expect(controller.state.value, isNull);
      expect(server.stopped, isEmpty);
    });

    // AC-5
    testWidgets('AC-5 시간 초과 뒤 늦게 성공하면 그 id 로 stop 정확히 1건', (tester) async {
      final controller = _controller();
      unawaited(
        newClient().startSession(
          controller,
          sourceLang: 'ko',
          targetLang: 'en',
        ),
      );
      await tester.pump(const Duration(seconds: 10));
      expect(controller.state.error, isA<TimeoutException>());

      await tester.pump(const Duration(seconds: 3));
      server.succeed(0, 'late-rtmp');
      await tester.pump();
      await tester.pump(const Duration(seconds: 20));

      expect(server.stopped, ['late-rtmp']);
      // The late session never reaches the controller, so no other teardown
      // path can see it and stop it a second time.
      expect(controller.state.hasError, isTrue);
      expect(controller.state.error, isA<TimeoutException>());
      expect(controller.state.value, isNull);
      expect(tester.takeException(), isNull);
    });

    // AC-6
    testWidgets('AC-6 시간 초과 뒤 연결 실패(ClientException)로 끝나면 stop 0건', (
      tester,
    ) async {
      final controller = _controller();
      unawaited(
        newClient().startSession(
          controller,
          sourceLang: 'ko',
          targetLang: 'en',
        ),
      );
      await tester.pump(const Duration(seconds: 10));

      server.refuse(0);
      await tester.pump();
      await tester.pump(const Duration(seconds: 20));

      expect(server.stopped, isEmpty);
      expect(controller.state.error, isA<TimeoutException>());
      expect(tester.takeException(), isNull);
    });

    // AC-6
    testWidgets('AC-6 시간 초과 뒤 500 + 비JSON 본문이면 stop 0건', (tester) async {
      final controller = _controller();
      unawaited(
        newClient().startSession(
          controller,
          sourceLang: 'ko',
          targetLang: 'en',
        ),
      );
      await tester.pump(const Duration(seconds: 10));

      server.serverError(0);
      await tester.pump();
      await tester.pump(const Duration(seconds: 20));

      expect(server.stopped, isEmpty);
      expect(controller.state.error, isA<TimeoutException>());
      expect(tester.takeException(), isNull);
    });

    // AC-7
    testWidgets('AC-7 즉시 200 이면 세션이 컨트롤러에 들어가고 stop 0건', (tester) async {
      final controller = _controller();
      unawaited(
        newClient().startSession(
          controller,
          sourceLang: 'ko',
          targetLang: 'en',
        ),
      );
      await tester.pump();
      server.succeed(0, 'rtmp-ok');
      await tester.pump();

      expect(controller.state.hasError, isFalse);
      expect(controller.state.value?.sessionId, 'rtmp-ok');
      expect(controller.state.value?.webSocketUrl, 'ws://x');

      await tester.pump(const Duration(seconds: 20));
      expect(server.stopped, isEmpty);
      expect(controller.state.value?.sessionId, 'rtmp-ok');
    });

    // AC-7
    testWidgets('AC-7 9초에 200 이면 정상 세션, 이후 20초 지나도 stop 0건', (tester) async {
      final controller = _controller();
      unawaited(
        newClient().startSession(
          controller,
          sourceLang: 'ko',
          targetLang: 'en',
        ),
      );
      await tester.pump(const Duration(seconds: 9));
      expect(controller.state.isLoading, isTrue);
      server.succeed(0, 'rtmp-9s');
      await tester.pump();

      expect(controller.state.value?.sessionId, 'rtmp-9s');
      await tester.pump(const Duration(seconds: 20));
      expect(server.stopped, isEmpty);
      expect(controller.state.value?.sessionId, 'rtmp-9s');
    });

    // AC-7 (boundary: an in-time failure keeps its own error type)
    testWidgets('AC-7 제한 안의 연결 실패는 TimeoutException 이 아닌 원래 에러', (
      tester,
    ) async {
      final controller = _controller();
      unawaited(
        newClient().startSession(
          controller,
          sourceLang: 'ko',
          targetLang: 'en',
        ),
      );
      await tester.pump();
      server.refuse(0);
      await tester.pump();

      expect(controller.state.hasError, isTrue);
      // Still the original cause, not a TimeoutException — now wrapped with
      // the device network check taken after it.
      expect(
        controller.state.error,
        isA<StartConnectionFailure>().having(
          (e) => e.cause,
          'cause',
          isA<http.ClientException>(),
        ),
      );
      await tester.pump(const Duration(seconds: 20));
      expect(server.stopped, isEmpty);
    });

    // AC-5 (ordering: the late session must not clobber a newer one)
    testWidgets('AC-5 시간 초과 뒤 다시 Start 해 성공한 다음 첫 세션이 늦게 오면 늦은 것만 stop', (
      tester,
    ) async {
      final controller = _controller();
      final client = newClient();
      unawaited(
        client.startSession(controller, sourceLang: 'ko', targetLang: 'en'),
      );
      await tester.pump(const Duration(seconds: 10));
      expect(controller.state.error, isA<TimeoutException>());

      unawaited(
        client.startSession(controller, sourceLang: 'ko', targetLang: 'en'),
      );
      await tester.pump();
      server.succeed(1, 'fresh');
      await tester.pump();
      expect(controller.state.value?.sessionId, 'fresh');

      server.succeed(0, 'stale');
      await tester.pump();
      await tester.pump(const Duration(seconds: 20));

      expect(server.stopped, ['stale']);
      expect(controller.state.value?.sessionId, 'fresh');
      expect(tester.takeException(), isNull);
    });

    // AC-5 (the late stop failing is swallowed, and is not retried)
    testWidgets('AC-5 늦은 세션의 stop 이 실패해도 예외가 새지 않고 재시도하지 않는다', (tester) async {
      server.stopFails = true;
      final controller = _controller();
      unawaited(
        newClient().startSession(
          controller,
          sourceLang: 'ko',
          targetLang: 'en',
        ),
      );
      await tester.pump(const Duration(seconds: 10));

      server.succeed(0, 'late-offline');
      await tester.pump();
      await tester.pump(const Duration(seconds: 30));

      expect(server.stopped, ['late-offline']);
      expect(tester.takeException(), isNull);
    });
  });

  group('URL 탭', () {
    late MicServerTtsService tts;

    setUp(() {
      tts = MicServerTtsService(ApiConfig.local());
    });

    Widget hostFor(RestClient client, Widget child) => ProviderScope(
      overrides: [restClientProvider.overrideWithValue(client)],
      child: MaterialApp(home: Scaffold(body: child)),
    );

    Future<ProviderContainer> mountTab(
      WidgetTester tester,
      RestClient client,
    ) async {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        hostFor(client, RtmpTranslationTab(service: tts)),
      );
      return ProviderScope.containerOf(
        tester.element(find.byType(RtmpTranslationTab)),
      );
    }

    Future<void> tapStart(WidgetTester tester) async {
      await tester.tap(find.widgetWithText(ElevatedButton, 'Start'));
      await tester.pump();
    }

    VoidCallback? startOnPressed(WidgetTester tester) => tester
        .widget<ElevatedButton>(find.widgetWithText(ElevatedButton, 'Start'))
        .onPressed;

    /// Lets the SnackBar run out so no timer outlives the test.
    Future<void> drain(WidgetTester tester) async {
      await tester.pump(const Duration(seconds: 10));
      await tester.pumpAndSettle();
    }

    // AC-8
    testWidgets('AC-8 응답이 없으면 10초에 시간 초과 문구, 버튼 해제, 화면 waiting', (
      tester,
    ) async {
      final container = await mountTab(tester, newClient());
      await tapStart(tester);

      await tester.pump(const Duration(milliseconds: 9900));
      expect(find.text(_timeoutText), findsNothing);
      // While waiting, the button reads 'Starting...' and cannot be pressed.
      expect(
        tester
            .widget<ElevatedButton>(
              find.widgetWithText(ElevatedButton, 'Starting...'),
            )
            .onPressed,
        isNull,
      );

      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 750));

      expect(find.text(_timeoutText), findsOneWidget);
      expect(find.text(_failedText), findsNothing);
      expect(startOnPressed(tester), isNotNull);
      expect(
        container.read(rtmpScreenFlowProvider).value?.status,
        ScreenState.waiting,
      );
      expect(container.read(startSessionResultProvider).value, isNull);
      expect(tester.takeException(), isNull);

      await drain(tester);
    });

    testWidgets('Start 대기 중에는 버튼에 스피너와 Starting... 이 보이고, 끝나면 Start 로 돌아온다', (
      tester,
    ) async {
      await mountTab(tester, newClient());
      await tapStart(tester);

      await tester.pump(const Duration(milliseconds: 500));
      final starting = find.widgetWithText(ElevatedButton, 'Starting...');
      expect(starting, findsOneWidget);
      expect(tester.widget<ElevatedButton>(starting).onPressed, isNull);
      expect(
        find.descendant(
          of: starting,
          matching: find.byType(CircularProgressIndicator),
        ),
        findsOneWidget,
      );

      await tester.pump(const Duration(milliseconds: 9500));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 750));
      expect(find.text('Starting...'), findsNothing);
      expect(startOnPressed(tester), isNotNull);

      await drain(tester);
    });

    // AC-9 (start-fail-cause: refused + network present -> unreachable)
    testWidgets('AC-9 연결 거부면 서버에 닿지 못함 문구, 시간 초과 문구 없음', (tester) async {
      final container = await mountTab(tester, newClient());
      await tapStart(tester);
      server.refuse(0);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 750));

      expect(find.text(_unreachableText), findsOneWidget);
      expect(find.text(_failedText), findsNothing);
      expect(find.text(_timeoutText), findsNothing);
      expect(startOnPressed(tester), isNotNull);
      expect(
        container.read(rtmpScreenFlowProvider).value?.status,
        ScreenState.waiting,
      );

      // Running past the deadline must not add the timeout message later.
      await tester.pump(const Duration(seconds: 11));
      expect(find.text(_timeoutText), findsNothing);
      expect(server.stopped, isEmpty);
      await drain(tester);
    });

    // AC-9 (start-fail-cause: 5xx -> server error copy)
    testWidgets('AC-9 500 + 비JSON 본문이면 서버 오류 문구, 시간 초과 문구 없음', (tester) async {
      await mountTab(tester, newClient());
      await tapStart(tester);
      server.serverError(0);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 750));

      expect(find.text(_serverErrorText), findsOneWidget);
      expect(find.text(_failedText), findsNothing);
      expect(find.text(_timeoutText), findsNothing);
      expect(startOnPressed(tester), isNotNull);
      await drain(tester);
    });

    // AC-10
    testWidgets('AC-10 시간 초과 뒤 늦게 성공하면 stop 1건, 화면 waiting 유지', (tester) async {
      final container = await mountTab(tester, newClient());
      await tapStart(tester);
      await tester.pump(const Duration(seconds: 10));
      await tester.pump();
      expect(find.text(_timeoutText), findsOneWidget);

      server.succeed(0, 'late-rtmp-tab');
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));

      expect(server.stopped, ['late-rtmp-tab']);
      expect(
        container.read(rtmpScreenFlowProvider).value?.status,
        ScreenState.waiting,
      );
      expect(container.read(startSessionResultProvider).value, isNull);
      expect(tester.takeException(), isNull);

      await drain(tester);
      expect(server.stopped, ['late-rtmp-tab']);
      expect(tester.takeException(), isNull);
    });

    // AC-10 (dispose between timeout and late arrival: the client still owns it)
    testWidgets('AC-10 시간 초과 뒤 탭을 떠난 다음 늦게 성공해도 stop 정확히 1건', (tester) async {
      final client = newClient();
      final container = await mountTab(tester, client);
      await tapStart(tester);
      await tester.pump(const Duration(seconds: 10));
      await tester.pump();

      await tester.pumpWidget(hostFor(client, const SizedBox.shrink()));
      await tester.pumpAndSettle();

      server.succeed(0, 'late-after-swipe');
      await tester.pump();
      await tester.pumpAndSettle();

      expect(server.stopped, ['late-after-swipe']);
      expect(container.read(startSessionResultProvider).value, isNull);
      expect(tester.takeException(), isNull);
      await drain(tester);
      expect(server.stopped, ['late-after-swipe']);
    });

    // AC-10 (dispose while the POST is in flight, then timeout, then late
    // success: the orphan path sees no value, so the stop is not doubled)
    testWidgets('AC-10 Start 중 탭을 떠나고 시간 초과 뒤 늦게 성공하면 stop 정확히 1건', (
      tester,
    ) async {
      final client = newClient();
      final container = await mountTab(tester, client);
      await tapStart(tester);

      await tester.pumpWidget(hostFor(client, const SizedBox.shrink()));
      await tester.pump();

      await tester.pump(const Duration(seconds: 10));
      server.succeed(0, 'late-in-flight');
      await tester.pump();
      await tester.pumpAndSettle();

      expect(server.stopped, ['late-in-flight']);
      expect(container.read(startSessionResultProvider).value, isNull);
      expect(tester.takeException(), isNull);
      await drain(tester);
      expect(server.stopped, ['late-in-flight']);
    });

    // AC-10 (regression: an in-time arrival after swipe stays the orphan
    // path's job, and the client must not add a second stop)
    testWidgets('AC-10 Start 중 탭을 떠나고 제한 안에 성공하면 stop 정확히 1건', (tester) async {
      final client = newClient();
      final container = await mountTab(tester, client);
      await tapStart(tester);

      await tester.pumpWidget(hostFor(client, const SizedBox.shrink()));
      await tester.pump();

      await tester.pump(const Duration(seconds: 2));
      server.succeed(0, 'orphan-in-time');
      await tester.pump();
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 20));

      expect(server.stopped, ['orphan-in-time']);
      expect(container.read(startSessionResultProvider).value, isNull);
      expect(tester.takeException(), isNull);
      await drain(tester);
      expect(server.stopped, ['orphan-in-time']);
    });
  });
}
