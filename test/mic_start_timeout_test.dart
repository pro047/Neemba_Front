import 'dart:async';
import 'dart:convert';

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
import 'package:mvp/mic_client.dart';
import 'package:mvp/mic_permission.dart';
import 'package:mvp/mic_server_tts_service.dart';
import 'package:mvp/mic_translation_tab.dart';
import 'package:mvp/provider/mic_client_provider.dart';
import 'package:mvp/provider/mic_permission_provider.dart';
import 'package:mvp/provider/mic_result_provider.dart';
import 'package:mvp/provider/screen_change_provider.dart';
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

const String _timeoutText = 'Server is not responding. Please try again.';
const String _failedText = "Couldn't start translation. Please try again.";
const String _unreachableText =
    "Couldn't reach the server. Please try again later.";
const String _serverErrorText =
    "The server couldn't start translation. Please try again later.";
const String _startPath = '/api/mic/start';
const String _stopPath = '/api/mic/stop';

/// Stands in for the server. Every start POST gets its own Completer that the
/// test settles at the moment it chooses on the fake clock; every stop POST is
/// recorded by the sessionId in its body.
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

  // The device check is injected so no test reaches the real plugin channel;
  // [wifi] keeps a refused connection on the "unreachable" path.
  MicClient newClient() => MicClient(
    ApiConfig.local(),
    httpClient: server.client,
    checkConnectivity: () async => const [ConnectivityResult.wifi],
  );

  group('MicClient.startMic', () {
    // AC-11
    testWidgets('AC-11 응답이 없으면 9.9초엔 로딩, 10초에 TimeoutException', (
      tester,
    ) async {
      final controller = _controller();
      unawaited(
        newClient().startMic(controller, sourceLang: 'ko-KR', targetLang: 'en'),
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

    // AC-12
    testWidgets('AC-12 시간 초과 뒤 늦게 성공하면 /api/mic/stop 정확히 1건', (
      tester,
    ) async {
      final controller = _controller();
      unawaited(
        newClient().startMic(controller, sourceLang: 'ko-KR', targetLang: 'en'),
      );
      await tester.pump(const Duration(seconds: 10));
      expect(controller.state.error, isA<TimeoutException>());

      await tester.pump(const Duration(seconds: 4));
      server.succeed(0, 'late-mic');
      await tester.pump();
      await tester.pump(const Duration(seconds: 20));

      expect(server.stopped, ['late-mic']);
      expect(controller.state.error, isA<TimeoutException>());
      expect(controller.state.value, isNull);
      expect(tester.takeException(), isNull);
    });

    // AC-12
    testWidgets('AC-12 시간 초과 뒤 연결 실패로 끝나면 stop 0건', (tester) async {
      final controller = _controller();
      unawaited(
        newClient().startMic(controller, sourceLang: 'ko-KR', targetLang: 'en'),
      );
      await tester.pump(const Duration(seconds: 10));

      server.refuse(0);
      await tester.pump();
      await tester.pump(const Duration(seconds: 20));

      expect(server.stopped, isEmpty);
      expect(tester.takeException(), isNull);
    });

    // AC-12
    testWidgets('AC-12 시간 초과 뒤 500 + 비JSON 본문이면 stop 0건', (tester) async {
      final controller = _controller();
      unawaited(
        newClient().startMic(controller, sourceLang: 'ko-KR', targetLang: 'en'),
      );
      await tester.pump(const Duration(seconds: 10));

      server.serverError(0);
      await tester.pump();
      await tester.pump(const Duration(seconds: 20));

      expect(server.stopped, isEmpty);
      expect(tester.takeException(), isNull);
    });

    // AC-12 (regression: the normal path is unchanged and never stops)
    testWidgets('AC-12 9초에 200 이면 정상 세션, 이후 20초 지나도 stop 0건', (tester) async {
      final controller = _controller();
      unawaited(
        newClient().startMic(controller, sourceLang: 'ko-KR', targetLang: 'en'),
      );
      await tester.pump(const Duration(seconds: 9));
      expect(controller.state.isLoading, isTrue);
      server.succeed(0, 'mic-9s');
      await tester.pump();

      expect(controller.state.value?.sessionId, 'mic-9s');
      await tester.pump(const Duration(seconds: 20));
      expect(server.stopped, isEmpty);
      expect(controller.state.value?.sessionId, 'mic-9s');
    });

    // AC-12 (ordering: the late session must not clobber a newer one)
    testWidgets('AC-12 시간 초과 뒤 다시 Start 해 성공한 다음 첫 세션이 늦게 오면 늦은 것만 stop', (
      tester,
    ) async {
      final controller = _controller();
      final client = newClient();
      unawaited(
        client.startMic(controller, sourceLang: 'ko-KR', targetLang: 'en'),
      );
      await tester.pump(const Duration(seconds: 10));

      unawaited(
        client.startMic(controller, sourceLang: 'ko-KR', targetLang: 'en'),
      );
      await tester.pump();
      server.succeed(1, 'fresh-mic');
      await tester.pump();
      expect(controller.state.value?.sessionId, 'fresh-mic');

      server.succeed(0, 'stale-mic');
      await tester.pump();
      await tester.pump(const Duration(seconds: 20));

      expect(server.stopped, ['stale-mic']);
      expect(controller.state.value?.sessionId, 'fresh-mic');
      expect(tester.takeException(), isNull);
    });
  });

  group('MIC 탭', () {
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

    /// Lets the SnackBar run out so no timer outlives the test.
    Future<void> drain(WidgetTester tester) async {
      await tester.pump(const Duration(seconds: 10));
      await tester.pumpAndSettle();
    }

    void expectStartReleased(WidgetTester tester) {
      expect(find.text('Starting...'), findsNothing);
      final button = find.widgetWithText(ElevatedButton, 'Start');
      expect(button, findsOneWidget);
      expect(tester.widget<ElevatedButton>(button).onPressed, isNotNull);
    }

    // AC-13
    testWidgets('AC-13 응답이 없으면 10초에 시간 초과 문구, 버튼 해제, 화면 waiting', (
      tester,
    ) async {
      final container = await mountTab(tester, newClient());
      await tapStart(tester);

      await tester.pump(const Duration(milliseconds: 9900));
      expect(find.text(_timeoutText), findsNothing);
      expect(find.text('Starting...'), findsOneWidget);

      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 750));

      expect(find.text(_timeoutText), findsOneWidget);
      expect(find.text(_failedText), findsNothing);
      expectStartReleased(tester);
      expect(
        container.read(micScreenFlowProvider).value?.status,
        ScreenState.waiting,
      );
      expect(container.read(micResultProvider).value, isNull);
      expect(tester.takeException(), isNull);

      await drain(tester);
    });

    // AC-14 (start-fail-cause: refused + network present -> unreachable)
    testWidgets('AC-14 연결 거부면 서버에 닿지 못함 문구, 시간 초과 문구 없음', (tester) async {
      final container = await mountTab(tester, newClient());
      await tapStart(tester);
      server.refuse(0);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 750));

      expect(find.text(_unreachableText), findsOneWidget);
      expect(find.text(_failedText), findsNothing);
      expect(find.text(_timeoutText), findsNothing);
      expectStartReleased(tester);
      expect(
        container.read(micScreenFlowProvider).value?.status,
        ScreenState.waiting,
      );

      await tester.pump(const Duration(seconds: 11));
      expect(find.text(_timeoutText), findsNothing);
      expect(server.stopped, isEmpty);
      await drain(tester);
    });

    // AC-14 (start-fail-cause: 5xx -> server error copy)
    testWidgets('AC-14 500 + 비JSON 본문이면 서버 오류 문구, 시간 초과 문구 없음', (
      tester,
    ) async {
      await mountTab(tester, newClient());
      await tapStart(tester);
      server.serverError(0);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 750));

      expect(find.text(_serverErrorText), findsOneWidget);
      expect(find.text(_failedText), findsNothing);
      expect(find.text(_timeoutText), findsNothing);
      expectStartReleased(tester);
      await drain(tester);
    });

    // AC-15
    testWidgets('AC-15 시간 초과 뒤 늦게 성공하면 /api/mic/stop 1건, 화면 waiting 유지', (
      tester,
    ) async {
      final container = await mountTab(tester, newClient());
      await tapStart(tester);
      await tester.pump(const Duration(seconds: 10));
      await tester.pump();
      expect(find.text(_timeoutText), findsOneWidget);

      server.succeed(0, 'late-mic-tab');
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));

      expect(server.stopped, ['late-mic-tab']);
      expect(
        container.read(micScreenFlowProvider).value?.status,
        ScreenState.waiting,
      );
      expect(container.read(micResultProvider).value, isNull);
      expectStartReleased(tester);
      expect(tester.takeException(), isNull);

      await drain(tester);
      expect(server.stopped, ['late-mic-tab']);
      expect(tester.takeException(), isNull);
    });

    // AC-15 (dispose while the POST is in flight, then timeout, then late
    // success: the orphan path sees no value, so the stop is not doubled)
    testWidgets('AC-15 Start 중 탭을 떠나고 시간 초과 뒤 늦게 성공하면 stop 정확히 1건', (
      tester,
    ) async {
      final client = newClient();
      final container = await mountTab(tester, client);
      await tapStart(tester);

      await tester.pumpWidget(hostFor(client, const SizedBox.shrink()));
      await tester.pump();

      await tester.pump(const Duration(seconds: 10));
      expect(container.read(micResultProvider).isLoading, isFalse);

      server.succeed(0, 'late-mic-in-flight');
      await tester.pump();
      await tester.pumpAndSettle();

      expect(server.stopped, ['late-mic-in-flight']);
      expect(container.read(micResultProvider).value, isNull);
      expect(tester.takeException(), isNull);
      await drain(tester);
      expect(server.stopped, ['late-mic-in-flight']);
    });

    // AC-15 (regression: an in-time arrival after swipe stays the orphan
    // path's job, and the client must not add a second stop)
    testWidgets('AC-15 Start 중 탭을 떠나고 제한 안에 성공하면 stop 정확히 1건', (
      tester,
    ) async {
      final client = newClient();
      final container = await mountTab(tester, client);
      await tapStart(tester);

      await tester.pumpWidget(hostFor(client, const SizedBox.shrink()));
      await tester.pump();

      await tester.pump(const Duration(seconds: 2));
      server.succeed(0, 'mic-orphan-in-time');
      await tester.pump();
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 20));

      expect(server.stopped, ['mic-orphan-in-time']);
      expect(container.read(micResultProvider).value, isNull);
      expect(tester.takeException(), isNull);
      await drain(tester);
    });
  });
}
