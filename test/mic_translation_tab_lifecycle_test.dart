import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_audio_capture/flutter_audio_capture.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mvp/api_config.dart';
import 'package:mvp/audio_capture_service.dart';
import 'package:mvp/mic_client.dart';
import 'package:mvp/mic_server_tts_service.dart';
import 'package:mvp/mic_translation_tab.dart';
import 'package:mvp/node_ws_client.dart';
import 'package:mvp/provider/mic_client_provider.dart';
import 'package:mvp/provider/mic_result_provider.dart';
import 'package:mvp/provider/node_ws_client_provider.dart';
import 'package:mvp/provider/screen_awake_provider.dart';
import 'package:mvp/provider/screen_change_provider.dart';
import 'package:mvp/provider/ws_client_provider.dart';
import 'package:mvp/screen_awake.dart';
import 'package:mvp/type.dart';
import 'package:mvp/ws_client.dart';

const String _sessionEnded = '세션이 종료되었습니다. 다시 시작해 주세요.';
const String _recoveryFailed = '연결 복구 실패. 다시 시작해 주세요.';

/// Hands out session 'mic-1' at once and records stops.
class _FakeMicClient extends MicClient {
  _FakeMicClient(super.config);

  final List<String> stoppedSessions = <String>[];

  @override
  Future<void> startMic(
    StateController<AsyncValue<StartSessionResponse?>> resultController, {
    required String sourceLang,
    required String targetLang,
  }) async {
    resultController.state = AsyncValue.data(
      StartSessionResponse(
        sessionId: 'mic-1',
        webSocketUrl: 'ws://127.0.0.1:1/ws',
      ),
    );
  }

  @override
  Future<void> stopSession(String sessionId) async {
    stoppedSessions.add(sessionId);
  }
}

/// Uplink stand-in: captures onSessionLost, reports whatever link state the
/// test sets.
class _FakeNodeWs extends NodeWsClient {
  _FakeNodeWs() : super('http://127.0.0.1:1', null);

  bool connectedOverride = true;
  void Function(Object reason)? onSessionLost;

  @override
  Future<void> connect({
    required String sessionId,
    void Function(Object reason)? onSessionLost,
  }) async {
    this.onSessionLost = onSessionLost;
  }

  @override
  NodeWsClientStats get stats => NodeWsClientStats(
    sessionId: 'mic-1',
    connected: connectedOverride,
    sentFrames: 0,
    sentBytes: 0,
    queuedFrames: 0,
    queuedBytes: 0,
    droppedFrames: 0,
    droppedBytes: 0,
    reconnectAttempts: 0,
    reconnectSuccesses: 0,
    connectedAt: null,
  );

  @override
  void send(Uint8List data) {}

  @override
  Future<void> close() async {}
}

/// Downlink stand-in: captures the retry callbacks, reports whatever link
/// state the test sets, and counts what the tab asks of it.
class _FakeWsClient extends WsClient {
  _FakeWsClient() : super(clientId: () => null);

  bool connectedOverride = true;
  int connectCalls = 0;
  final List<bool> foregroundCalls = <bool>[];
  void Function(Object error)? onPermanentFailure;

  @override
  bool get isConnected => connectedOverride;

  @override
  Future<void> connectWithRetry({
    required String sessionId,
    required String webSocketUrl,
    required void Function(String) onText,
    required int maxRetries,
    Duration initialBackoff = const Duration(seconds: 1),
    Duration maxBackoff = kWsMaxBackoff,
    void Function(int attempt)? onReconnectAttempt,
    void Function()? onReconnected,
    void Function(Object error)? onPermanentFailure,
  }) async {
    connectCalls++;
    this.onPermanentFailure = onPermanentFailure;
  }

  @override
  void setForeground(bool foreground) {
    foregroundCalls.add(foreground);
  }

  @override
  void stopReconnecting() {}

  @override
  Future<void> close() async {}
}

class _FakeAudioCapture extends AudioCaptureService {
  _FakeAudioCapture() : super(FlutterAudioCapture());

  bool capturing = false;
  bool stopped = false;

  @override
  Future<void> initAudioCapture() async {}

  @override
  Future<void> startCapture(void Function(Uint8List data) onAudioFrame) async {
    capturing = true;
  }

  @override
  Future<void> stopCapture() async {
    capturing = false;
    stopped = true;
  }
}

class _FakeMicTts extends MicServerTtsService {
  _FakeMicTts(super.config, {required super.player});

  @override
  Future<void> stop() async {}
}

class _RecordingPlatform implements ScreenAwakePlatform {
  final List<bool> calls = <bool>[];

  @override
  Future<void> setKeepScreenOn(bool on) async {
    calls.add(on);
  }
}

/// Delivers a lifecycle change the way the engine does, through the
/// `flutter/lifecycle` channel (handleAppLifecycleStateChanged is protected).
Future<void> _setLifecycle(AppLifecycleState state) async {
  await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .handlePlatformMessage(
        'flutter/lifecycle',
        const StringCodec().encodeMessage(state.toString()),
        (_) {},
      );
}

void main() {
  late _FakeMicClient micClient;
  late _FakeNodeWs nodeWs;
  late _FakeWsClient wsClient;
  late _FakeAudioCapture audioCapture;
  late _FakeMicTts micTts;
  late _RecordingPlatform platform;
  late ScreenAwakeController screenAwake;

  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    dotenv.loadFromString(envString: 'HOST=http://127.0.0.1:1');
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
    final config = ApiConfig.local();
    micClient = _FakeMicClient(config);
    nodeWs = _FakeNodeWs();
    wsClient = _FakeWsClient();
    audioCapture = _FakeAudioCapture();
    micTts = _FakeMicTts(config, player: null);
    platform = _RecordingPlatform();
    screenAwake = ScreenAwakeController(platform);
  });

  // Inline: `Override` is not exported from the flutter_riverpod barrel.
  Widget hostFor(Widget child) => ProviderScope(
    overrides: [
      micClientProvider.overrideWithValue(micClient),
      nodeWsClientProvider.overrideWithValue(nodeWs),
      micWsClientProvider.overrideWithValue(wsClient),
      screenAwakeProvider.overrideWithValue(screenAwake),
    ],
    child: MaterialApp(home: Scaffold(body: child)),
  );

  Widget tab() =>
      MicTranslationTab(audioCapture: audioCapture, micTtsService: micTts);

  Future<ProviderContainer> mountTab(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(hostFor(tab()));
    return ProviderScope.containerOf(
      tester.element(find.byType(MicTranslationTab)),
    );
  }

  Future<void> tapStart(WidgetTester tester) async {
    await tester.tap(find.widgetWithText(ElevatedButton, 'Start'));
    await tester.pumpAndSettle();
  }

  Future<void> swipeAway(WidgetTester tester) async {
    await tester.pumpWidget(hostFor(const SizedBox.shrink()));
    await tester.pumpAndSettle();
  }

  testWidgets('AC-16 Start에서 화면 유지를 켜고 Stop에서 끈다', (tester) async {
    await mountTab(tester);
    expect(platform.calls, isEmpty);

    await tapStart(tester);
    expect(platform.calls, [true]);
    expect(screenAwake.isHeld, isTrue);

    await tester.tap(find.widgetWithText(ElevatedButton, 'Stop'));
    await tester.pumpAndSettle();

    expect(platform.calls, [true, false]);
    expect(screenAwake.isHeld, isFalse);
    expect(micClient.stoppedSessions, ['mic-1']);
  });

  testWidgets('AC-17 세션 중 탭을 떠나면 화면 유지를 끈다', (tester) async {
    await mountTab(tester);
    await tapStart(tester);
    expect(platform.calls, [true]);

    await swipeAway(tester);

    expect(platform.calls, [true, false]);
    expect(screenAwake.isHeld, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('AC-18 다운링크 재연결 포기에서 화면 유지를 끈다', (tester) async {
    await mountTab(tester);
    await tapStart(tester);

    wsClient.onPermanentFailure!('x');
    await tester.pumpAndSettle();

    expect(platform.calls, [true, false]);
    expect(micClient.stoppedSessions, ['mic-1']);
    // Lifecycle starts as null in tests, which counts as foreground: shown now.
    expect(find.text(_recoveryFailed), findsOneWidget);
  });

  testWidgets('AC-19 업링크 세션 소실에서 화면 유지를 끈다', (tester) async {
    await mountTab(tester);
    await tapStart(tester);

    nodeWs.onSessionLost!('x');
    await tester.pumpAndSettle();

    expect(platform.calls, [true, false]);
    expect(micClient.stoppedSessions, ['mic-1']);
    expect(find.text(_sessionEnded), findsOneWidget);
  });

  testWidgets('AC-20 화면 복귀 시 링크가 죽어 있으면 세션을 끝내고 안내한다', (tester) async {
    final container = await mountTab(tester);
    await tapStart(tester);
    expect(audioCapture.capturing, isTrue);

    wsClient.connectedOverride = false;
    nodeWs.connectedOverride = false;
    await _setLifecycle(AppLifecycleState.paused);
    await _setLifecycle(AppLifecycleState.resumed);
    await tester.pumpAndSettle();

    expect(micClient.stoppedSessions, ['mic-1']);
    expect(audioCapture.capturing, isFalse);
    expect(audioCapture.stopped, isTrue);
    expect(container.read(micResultProvider).value, isNull);
    expect(
      container.read(micScreenFlowProvider).value?.status,
      ScreenState.waiting,
    );
    expect(find.text(_sessionEnded), findsOneWidget);
    expect(wsClient.connectCalls, 1, reason: 'MIC는 재연결하지 않는다');
    expect(wsClient.foregroundCalls, isEmpty, reason: 'MIC는 park를 쓰지 않는다');
    expect(platform.calls, [true, false]);
  });

  testWidgets('AC-21 화면 복귀 시 링크가 살아 있으면 세션을 유지한다', (tester) async {
    final container = await mountTab(tester);
    await tapStart(tester);

    await _setLifecycle(AppLifecycleState.paused);
    await _setLifecycle(AppLifecycleState.resumed);
    await tester.pumpAndSettle();

    expect(micClient.stoppedSessions, isEmpty);
    expect(
      container.read(micScreenFlowProvider).value?.status,
      ScreenState.succeed,
    );
    expect(platform.calls, [true]);
    expect(find.text(_sessionEnded), findsNothing);
  });

  testWidgets('AC-23 비-foreground 중 세션이 끝나면 정리는 즉시, 안내는 복귀 뒤', (
    tester,
  ) async {
    await mountTab(tester);
    await tapStart(tester);

    // inactive, not paused: inactive keeps frames on, so a snackbar shown
    // right away would be built by the next pump and caught below.
    await _setLifecycle(AppLifecycleState.inactive);
    nodeWs.onSessionLost!('x');
    await tester.pumpAndSettle();

    expect(find.text(_sessionEnded), findsNothing);
    expect(micClient.stoppedSessions, ['mic-1']);
    expect(platform.calls, [true, false]);

    await _setLifecycle(AppLifecycleState.resumed);
    await tester.pumpAndSettle();

    expect(find.text(_sessionEnded), findsOneWidget);
  });

  group('경계', () {
    testWidgets('AC-23 보류 안내는 끝난 이유의 문구를 그대로 쓴다', (tester) async {
      await mountTab(tester);
      await tapStart(tester);

      await _setLifecycle(AppLifecycleState.inactive);
      wsClient.onPermanentFailure!('x');
      await tester.pumpAndSettle();
      expect(find.text(_recoveryFailed), findsNothing);
      expect(micClient.stoppedSessions, ['mic-1']);

      await _setLifecycle(AppLifecycleState.resumed);
      await tester.pumpAndSettle();

      expect(find.text(_recoveryFailed), findsOneWidget);
      expect(find.text(_sessionEnded), findsNothing);
    });

    testWidgets('AC-23 보류 안내는 한 번만 보인다', (tester) async {
      await mountTab(tester);
      await tapStart(tester);
      await _setLifecycle(AppLifecycleState.inactive);
      nodeWs.onSessionLost!('x');
      await tester.pumpAndSettle();
      await _setLifecycle(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(find.text(_sessionEnded), findsOneWidget);

      // Let the snackbar time out and leave.
      await tester.pump(const Duration(seconds: 10));
      await tester.pumpAndSettle();
      expect(find.text(_sessionEnded), findsNothing);

      await _setLifecycle(AppLifecycleState.inactive);
      await _setLifecycle(AppLifecycleState.resumed);
      await tester.pumpAndSettle();

      expect(find.text(_sessionEnded), findsNothing, reason: '보류는 보여준 뒤 비운다');
    });

    testWidgets('세션도 보류 안내도 없으면 복귀해도 아무 일도 없다', (tester) async {
      await mountTab(tester);
      wsClient.connectedOverride = false;
      nodeWs.connectedOverride = false;

      await _setLifecycle(AppLifecycleState.paused);
      await _setLifecycle(AppLifecycleState.resumed);
      await tester.pumpAndSettle();

      expect(micClient.stoppedSessions, isEmpty);
      expect(platform.calls, isEmpty);
      expect(find.byType(SnackBar), findsNothing);
    });

    testWidgets('업링크만 죽어 있어도 복귀 시 세션을 끝낸다', (tester) async {
      await mountTab(tester);
      await tapStart(tester);

      nodeWs.connectedOverride = false;
      await _setLifecycle(AppLifecycleState.paused);
      await _setLifecycle(AppLifecycleState.resumed);
      await tester.pumpAndSettle();

      expect(micClient.stoppedSessions, ['mic-1']);
      expect(platform.calls, [true, false]);
    });

    testWidgets('다운링크만 죽어 있어도 복귀 시 세션을 끝낸다', (tester) async {
      await mountTab(tester);
      await tapStart(tester);

      wsClient.connectedOverride = false;
      await _setLifecycle(AppLifecycleState.paused);
      await _setLifecycle(AppLifecycleState.resumed);
      await tester.pumpAndSettle();

      expect(micClient.stoppedSessions, ['mic-1']);
      expect(platform.calls, [true, false]);
    });

    testWidgets('MIC 탭은 WsClient.setForeground를 부르지 않는다', (tester) async {
      await mountTab(tester);
      await tapStart(tester);
      await _setLifecycle(AppLifecycleState.inactive);
      await _setLifecycle(AppLifecycleState.resumed);
      await tester.pumpAndSettle();

      expect(wsClient.foregroundCalls, isEmpty);
    });
  });

  group('micResumeAction', () {
    MicResumeAction act({
      required bool hasSession,
      required bool isStarting,
      required bool down,
      required bool up,
      required bool pending,
    }) => micResumeAction(
      hasSession: hasSession,
      isStarting: isStarting,
      downlinkConnected: down,
      uplinkConnected: up,
      hasPendingNotice: pending,
    );

    const bools = [true, false];

    // AC-22, one test per row of the design's decision table (§4.4).
    test('AC-22 행1 세션 보유·시작 중 아님·다운링크 끊김 → endSession', () {
      for (final up in bools) {
        for (final pending in bools) {
          expect(
            act(hasSession: true, isStarting: false, down: false, up: up, pending: pending),
            MicResumeAction.endSession,
            reason: 'up=$up pending=$pending',
          );
        }
      }
    });

    test('AC-22 행2 세션 보유·시작 중 아님·업링크 끊김 → endSession', () {
      for (final down in bools) {
        for (final pending in bools) {
          expect(
            act(hasSession: true, isStarting: false, down: down, up: false, pending: pending),
            MicResumeAction.endSession,
            reason: 'down=$down pending=$pending',
          );
        }
      }
    });

    test('AC-22 행3 세션 보유·링크 정상·보류 있음 → showPendingNotice', () {
      expect(
        act(hasSession: true, isStarting: false, down: true, up: true, pending: true),
        MicResumeAction.showPendingNotice,
      );
    });

    test('AC-22 행4 세션 보유·링크 정상·보류 없음 → none', () {
      expect(
        act(hasSession: true, isStarting: false, down: true, up: true, pending: false),
        MicResumeAction.none,
      );
    });

    test('AC-22 행5 시작 중이면 링크 상태와 무관하게 보류 여부만 본다', () {
      for (final down in bools) {
        for (final up in bools) {
          expect(
            act(hasSession: true, isStarting: true, down: down, up: up, pending: true),
            MicResumeAction.showPendingNotice,
            reason: 'down=$down up=$up pending=true',
          );
          expect(
            act(hasSession: true, isStarting: true, down: down, up: up, pending: false),
            MicResumeAction.none,
            reason: 'down=$down up=$up pending=false',
          );
        }
      }
    });

    test('AC-22 행6 세션 없음·보류 있음 → showPendingNotice', () {
      for (final starting in bools) {
        for (final down in bools) {
          for (final up in bools) {
            expect(
              act(hasSession: false, isStarting: starting, down: down, up: up, pending: true),
              MicResumeAction.showPendingNotice,
              reason: 'starting=$starting down=$down up=$up',
            );
          }
        }
      }
    });

    test('AC-22 행7 세션 없음·보류 없음 → none', () {
      for (final starting in bools) {
        for (final down in bools) {
          for (final up in bools) {
            expect(
              act(hasSession: false, isStarting: starting, down: down, up: up, pending: false),
              MicResumeAction.none,
              reason: 'starting=$starting down=$down up=$up',
            );
          }
        }
      }
    });
  });
}
