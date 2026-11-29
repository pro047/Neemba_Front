import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_audio_capture/flutter_audio_capture.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mvp/api_config.dart';
import 'package:mvp/audio_capture_service.dart';
import 'package:mvp/link_status.dart';
import 'package:mvp/listen_service.dart';
import 'package:mvp/mic_client.dart';
import 'package:mvp/mic_server_tts_service.dart';
import 'package:mvp/mic_translation_tab.dart';
import 'package:mvp/node_ws_client.dart';
import 'package:mvp/provider/listen_service_provider.dart';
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
const String _retryPrefix = '연결 끊김. 재연결 시도 중...';
const String _recovered = '연결이 복구되었습니다.';

/// The text on the link status line, or null when no line is on screen.
String? _lineText(WidgetTester tester) {
  final finder = find.byKey(LinkStatusLine.lineKey);
  if (finder.evaluate().isEmpty) return null;
  final text = tester.widget<Text>(finder);
  return text.data ?? text.textSpan?.toPlainText();
}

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
  bool throwOnConnect = false;
  int connectCalls = 0;
  final List<bool> foregroundCalls = <bool>[];
  int stopReconnectingCalls = 0;
  void Function(int attempt)? onReconnectAttempt;
  void Function()? onReconnected;
  void Function(Object error)? onPermanentFailure;
  void Function()? onParked;

  /// The maxRetries of every connectWithRetry call, in order.
  final List<int?> maxRetriesSeen = <int?>[];

  /// While set and not completed, the first connect is still in flight.
  Completer<void>? connectGate;

  @override
  bool get isConnected => connectedOverride;

  @override
  Future<void> connectWithRetry({
    required String sessionId,
    required String webSocketUrl,
    required void Function(String) onText,
    required int? maxRetries,
    Duration initialBackoff = const Duration(seconds: 1),
    Duration maxBackoff = kWsMaxBackoff,
    void Function(int attempt)? onReconnectAttempt,
    void Function()? onReconnected,
    void Function(Object error)? onPermanentFailure,
    void Function()? onParked,
  }) async {
    connectCalls++;
    maxRetriesSeen.add(maxRetries);
    this.onReconnectAttempt = onReconnectAttempt;
    this.onReconnected = onReconnected;
    this.onPermanentFailure = onPermanentFailure;
    this.onParked = onParked;
    final gate = connectGate;
    if (gate != null) {
      await gate.future;
    }
    if (throwOnConnect) {
      throw Exception('handshake failed');
    }
  }

  @override
  void setForeground(bool foreground) {
    foregroundCalls.add(foreground);
  }

  @override
  void stopReconnecting() {
    stopReconnectingCalls++;
  }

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

/// Records every listen-service platform call as `start:<wireName>` /
/// `stop` / `status`.
class _FakeListenPlatform implements ListenServicePlatform {
  bool startResult = true;
  NotificationPermissionStatus permission =
      NotificationPermissionStatus.granted;
  Completer<void>? startGate;
  final List<String> calls = <String>[];

  int count(String call) => calls.where((c) => c == call).length;

  @override
  Future<bool> start(ListenServiceType type) async {
    calls.add('start:${type.wireName}');
    final gate = startGate;
    if (gate != null) {
      await gate.future;
    }
    return startResult;
  }

  @override
  Future<void> stop() async {
    calls.add('stop');
  }

  @override
  Future<NotificationPermissionStatus> notificationPermissionStatus() async {
    calls.add('status');
    return permission;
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
  late _FakeListenPlatform listenPlatform;
  late ListenServiceController listenService;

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
    listenPlatform = _FakeListenPlatform();
    listenService = ListenServiceController(listenPlatform);
  });

  // Inline: `Override` is not exported from the flutter_riverpod barrel.
  Widget hostFor(Widget child) => ProviderScope(
    overrides: [
      micClientProvider.overrideWithValue(micClient),
      nodeWsClientProvider.overrideWithValue(nodeWs),
      micWsClientProvider.overrideWithValue(wsClient),
      screenAwakeProvider.overrideWithValue(screenAwake),
      listenServiceProvider.overrideWithValue(listenService),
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

  /// Pumps 1s at a time for 30s so queued snackbars (4s each) get their turn,
  /// and fails the moment any of [texts] is on screen.
  Future<void> expectNeverShown(
    WidgetTester tester,
    List<String> texts,
  ) async {
    for (var second = 0; second < 30; second++) {
      for (final text in texts) {
        expect(
          find.textContaining(text),
          findsNothing,
          reason: '"$text" shown at ${second}s',
        );
      }
      await tester.pump(const Duration(seconds: 1));
    }
  }

  group('재연결 토스트 (mic-bg-toast)', () {
    testWidgets('AC-1 화면 꺼진 동안 재시도 후 세션 소실 → 복귀 시 종료 안내만 보인다', (
      tester,
    ) async {
      await mountTab(tester);
      await tapStart(tester);

      await _setLifecycle(AppLifecycleState.paused);
      for (var attempt = 1; attempt <= 5; attempt++) {
        wsClient.onReconnectAttempt!(attempt);
      }
      nodeWs.onSessionLost!('x');
      await tester.pump();
      expect(micClient.stoppedSessions, ['mic-1']);

      await _setLifecycle(AppLifecycleState.resumed);
      await tester.pump();

      // The first snackbar after resume is the end notice, not a stale retry.
      expect(find.text(_sessionEnded), findsOneWidget);
      await expectNeverShown(tester, [_retryPrefix]);
    });

    testWidgets('AC-2 화면 꺼진 동안 재시도 후 복구 → 복귀해도 재시도·복구 토스트가 없다', (
      tester,
    ) async {
      final container = await mountTab(tester);
      await tapStart(tester);

      await _setLifecycle(AppLifecycleState.paused);
      wsClient.onReconnectAttempt!(1);
      wsClient.onReconnectAttempt!(2);
      wsClient.onReconnected!();
      await tester.pump();

      await _setLifecycle(AppLifecycleState.resumed);
      await tester.pump();

      await expectNeverShown(tester, [_retryPrefix, _recovered]);
      expect(micClient.stoppedSessions, isEmpty);
      expect(
        container.read(micScreenFlowProvider).value?.status,
        ScreenState.succeed,
      );
    });

    testWidgets('AC-3 inactive 에서도 재시도·복구 토스트를 띄우지 않는다', (tester) async {
      await mountTab(tester);
      await tapStart(tester);

      // inactive keeps frames on, so a snackbar shown now would be built.
      await _setLifecycle(AppLifecycleState.inactive);
      wsClient.onReconnectAttempt!(1);
      wsClient.onReconnected!();
      await tester.pumpAndSettle();

      expect(find.textContaining(_retryPrefix), findsNothing);
      expect(find.text(_recovered), findsNothing);
      await expectNeverShown(tester, [_retryPrefix, _recovered]);

      // Lifecycle state outlives the test; leave it foreground for the next.
      await _setLifecycle(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
    });

    // link-status (PRD 결정 6): foreground 에서도 재시도·복구 토스트는 없고
    // 상태 줄만 바뀐다. 원래 기대("토스트가 그대로 보인다")를 반전했다.
    testWidgets('AC-4 foreground 에서도 재시도·복구 토스트 대신 상태 줄만 바뀐다', (
      tester,
    ) async {
      await mountTab(tester);
      await tapStart(tester);

      wsClient.onReconnectAttempt!(1);
      await tester.pump();
      expect(find.textContaining(_retryPrefix), findsNothing);
      expect(_lineText(tester), '재연결 중');

      wsClient.onReconnected!();
      await tester.pump();
      expect(_lineText(tester), '연결됨');
      await expectNeverShown(tester, [_retryPrefix, _recovered]);
      expect(find.byType(SnackBar), findsNothing);
    });

    // link-status: 원래 기대("복귀 뒤 재시도부터 토스트가 다시 보인다")를 반전했다.
    testWidgets('AC-5 복귀 뒤의 재시도도 토스트 없이 상태 줄이 재연결 중이 된다', (
      tester,
    ) async {
      await mountTab(tester);
      await tapStart(tester);

      await _setLifecycle(AppLifecycleState.paused);
      await _setLifecycle(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(micClient.stoppedSessions, isEmpty);

      wsClient.onReconnectAttempt!(3);
      await tester.pump();

      expect(find.byType(SnackBar), findsNothing);
      expect(_lineText(tester), '재연결 중');
      await expectNeverShown(tester, [_retryPrefix]);
    });

    testWidgets('AC-6 화면 꺼진 동안 재시도를 받아도 탭은 재시도 루프를 건드리지 않는다', (
      tester,
    ) async {
      await mountTab(tester);
      await tapStart(tester);

      await _setLifecycle(AppLifecycleState.paused);
      for (var attempt = 1; attempt <= 3; attempt++) {
        wsClient.onReconnectAttempt!(attempt);
      }
      await tester.pump();

      expect(wsClient.foregroundCalls, isEmpty);
      expect(wsClient.stopReconnectingCalls, 0);
      expect(wsClient.connectCalls, 1);
      expect(micClient.stoppedSessions, isEmpty);

      await _setLifecycle(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(wsClient.foregroundCalls, isEmpty);
      expect(wsClient.stopReconnectingCalls, 0);
    });

    group('경계', () {
      testWidgets('AC-5 막힌 재시도는 복귀 뒤에 보류분으로 나오지 않는다', (tester) async {
        await mountTab(tester);
        await tapStart(tester);

        await _setLifecycle(AppLifecycleState.paused);
        wsClient.onReconnectAttempt!(1);
        wsClient.onReconnectAttempt!(2);
        await tester.pump();
        await _setLifecycle(AppLifecycleState.resumed);
        await tester.pump();

        wsClient.onReconnectAttempt!(3);
        await tester.pump();

        // link-status: no toast at all now, before or after resume — the
        // status line carries the state instead.
        expect(find.byType(SnackBar), findsNothing);
        expect(_lineText(tester), '재연결 중');
        await expectNeverShown(tester, [_retryPrefix]);
      });

      testWidgets('AC-3 hidden 에서도 재시도·복구 토스트를 띄우지 않는다', (tester) async {
        await mountTab(tester);
        await tapStart(tester);

        await _setLifecycle(AppLifecycleState.hidden);
        wsClient.onReconnectAttempt!(1);
        wsClient.onReconnected!();
        await tester.pump();

        await _setLifecycle(AppLifecycleState.resumed);
        await tester.pump();
        await expectNeverShown(tester, [_retryPrefix, _recovered]);
      });

      testWidgets('AC-1 같은 회차가 중복으로 와도 화면 꺼진 동안은 하나도 쌓이지 않는다', (
        tester,
      ) async {
        await mountTab(tester);
        await tapStart(tester);

        await _setLifecycle(AppLifecycleState.paused);
        wsClient.onReconnectAttempt!(1);
        wsClient.onReconnectAttempt!(1);
        await tester.pump();
        await _setLifecycle(AppLifecycleState.resumed);
        await tester.pump();

        expect(find.byType(SnackBar), findsNothing);
        await expectNeverShown(tester, [_retryPrefix]);
      });

      testWidgets('AC-4 탭을 떠난 뒤 재시도·복구 콜백이 와도 예외가 없다', (tester) async {
        await mountTab(tester);
        await tapStart(tester);
        final onAttempt = wsClient.onReconnectAttempt!;
        final onReconnected = wsClient.onReconnected!;

        await swipeAway(tester);
        onAttempt(1);
        onReconnected();
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.textContaining(_retryPrefix), findsNothing);
        expect(find.text(_recovered), findsNothing);
      });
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

  group('화면 끈 채 듣기 (fgs-listen)', () {
    Future<void> tapStop(WidgetTester tester) async {
      await tester.tap(find.widgetWithText(ElevatedButton, 'Stop'));
      await tester.pumpAndSettle();
    }

    testWidgets('AC-116 Start에서 microphone 서비스를 띄우고 Stop에서 내린다', (
      tester,
    ) async {
      await mountTab(tester);
      await tapStart(tester);

      expect(listenPlatform.count('start:microphoneMediaPlayback'), 1);
      expect(listenPlatform.count('start:mediaPlayback'), 0);
      expect(listenPlatform.count('stop'), 0);
      expect(listenService.isHeld, isTrue);
      expect(listenService.isRunning, isTrue);

      await tapStop(tester);

      expect(listenPlatform.count('start:microphoneMediaPlayback'), 1);
      expect(listenPlatform.count('stop'), 1);
      expect(listenService.isHeld, isFalse);
      expect(listenService.isRunning, isFalse);
    });

    testWidgets('AC-117 세션 중 탭을 떠나면 서비스를 내린다', (tester) async {
      await mountTab(tester);
      await tapStart(tester);

      await swipeAway(tester);

      expect(listenPlatform.count('start:microphoneMediaPlayback'), 1);
      expect(listenPlatform.count('stop'), 1);
      expect(listenService.isHeld, isFalse);
      expect(tester.takeException(), isNull);
    });

    testWidgets('AC-118 다운링크 재연결 포기에서 서비스를 내린다', (tester) async {
      await mountTab(tester);
      await tapStart(tester);

      wsClient.onPermanentFailure!('x');
      await tester.pumpAndSettle();

      expect(listenPlatform.count('stop'), 1, reason: '_shutdownSession의 두 번째 stop은 no-op');
      expect(listenService.isHeld, isFalse);
    });

    testWidgets('AC-118 업링크 세션 소실에서 서비스를 내린다', (tester) async {
      await mountTab(tester);
      await tapStart(tester);

      nodeWs.onSessionLost!('x');
      await tester.pumpAndSettle();

      expect(listenPlatform.count('stop'), 1);
      expect(listenService.isHeld, isFalse);
    });

    testWidgets('AC-118 복귀 시 링크가 죽어 있어 세션을 끝내면 서비스를 내린다', (tester) async {
      await mountTab(tester);
      await tapStart(tester);

      wsClient.connectedOverride = false;
      nodeWs.connectedOverride = false;
      await _setLifecycle(AppLifecycleState.paused);
      await _setLifecycle(AppLifecycleState.resumed);
      await tester.pumpAndSettle();

      expect(micClient.stoppedSessions, ['mic-1']);
      expect(listenPlatform.count('stop'), 1);
      expect(listenService.isHeld, isFalse);
    });

    testWidgets('AC-118 경계: 복귀 시 링크가 살아 있으면 서비스를 유지한다', (tester) async {
      await mountTab(tester);
      await tapStart(tester);

      await _setLifecycle(AppLifecycleState.paused);
      await _setLifecycle(AppLifecycleState.resumed);
      await tester.pumpAndSettle();

      expect(listenPlatform.count('stop'), 0);
      expect(listenService.isHeld, isTrue);
      expect(listenService.isRunning, isTrue);
    });

    testWidgets('AC-119 Start 흐름 중 예외(catch)에서도 start와 stop이 짝을 이룬다', (
      tester,
    ) async {
      wsClient.throwOnConnect = true;
      await mountTab(tester);

      await tapStart(tester);

      expect(listenPlatform.count('start:microphoneMediaPlayback'), 1);
      expect(listenPlatform.count('stop'), 1);
      expect(listenService.isHeld, isFalse);
      expect(find.text('마이크 시작에 실패했습니다. 다시 시도해 주세요.'), findsOneWidget);
    });

    testWidgets('AC-119 경계: 서비스 시작 실패여도 세션은 그대로 시작하고 끝에 stop을 보낸다', (
      tester,
    ) async {
      listenPlatform.startResult = false;
      final container = await mountTab(tester);
      await tapStart(tester);

      expect(listenService.isRunning, isFalse);
      expect(
        container.read(micScreenFlowProvider).value?.status,
        ScreenState.succeed,
      );

      await tapStop(tester);
      expect(listenPlatform.count('stop'), 1);
    });

    testWidgets('AC-120 알림 거부면 첫 Start에만 안내하고 세션은 시작한다', (tester) async {
      listenPlatform.permission = NotificationPermissionStatus.denied;
      final container = await mountTab(tester);

      await tapStart(tester);
      expect(find.text(kNotificationPermissionNotice), findsOneWidget);
      expect(
        container.read(micScreenFlowProvider).value?.status,
        ScreenState.succeed,
      );
      expect(listenPlatform.count('start:microphoneMediaPlayback'), 1);
      expect(listenPlatform.count('status'), greaterThanOrEqualTo(1));

      await tapStop(tester);
      await tester.pump(const Duration(seconds: 10));
      await tester.pumpAndSettle();
      expect(find.text(kNotificationPermissionNotice), findsNothing);

      await tapStart(tester);
      expect(find.text(kNotificationPermissionNotice), findsNothing, reason: '앱 실행당 한 번');
      expect(
        container.read(micScreenFlowProvider).value?.status,
        ScreenState.succeed,
      );
      expect(listenPlatform.count('start:microphoneMediaPlayback'), 2);
      expect(wsClient.foregroundCalls, isEmpty, reason: 'MIC는 setForeground를 부르지 않는다');
    });

    testWidgets('AC-120 알림 허용이면 안내가 없고 setForeground도 없다', (tester) async {
      await mountTab(tester);
      await tapStart(tester);
      expect(listenService.isRunning, isTrue);

      await _setLifecycle(AppLifecycleState.paused);
      await _setLifecycle(AppLifecycleState.resumed);
      await tester.pumpAndSettle();

      expect(listenPlatform.count('status'), greaterThanOrEqualTo(1));
      expect(find.text(kNotificationPermissionNotice), findsNothing);
      expect(wsClient.foregroundCalls, isEmpty);
    });

    testWidgets('AC-120 경계: 다른 탭이 이미 안내했으면 이 탭도 안내하지 않는다', (
      tester,
    ) async {
      listenPlatform.permission = NotificationPermissionStatus.denied;
      expect(
        listenService.claimNotificationNotice(NotificationPermissionStatus.denied),
        isTrue,
      );
      await mountTab(tester);

      await tapStart(tester);

      expect(find.text(kNotificationPermissionNotice), findsNothing);
      expect(listenPlatform.count('start:microphoneMediaPlayback'), 1);
    });
  });

  group('연결 상태 줄 (link-status)', () {
    Future<void> tapStop(WidgetTester tester) async {
      await tester.tap(find.widgetWithText(ElevatedButton, 'Stop'));
      await tester.pumpAndSettle();
    }

    testWidgets('AC-221 Start 전 줄 없음 → 첫 연결 중 재연결 중 → 완료 후 연결됨, MIC 예산 유지', (
      tester,
    ) async {
      await mountTab(tester);
      expect(find.byKey(LinkStatusLine.lineKey), findsNothing);

      wsClient.connectGate = Completer<void>();
      await tapStart(tester);
      expect(_lineText(tester), '재연결 중', reason: '첫 연결 완료 전');

      wsClient.connectGate!.complete();
      await tester.pumpAndSettle();
      expect(_lineText(tester), '연결됨');

      expect(wsClient.maxRetriesSeen, [kWsMaxRetriesMic]);
      expect(wsClient.maxRetriesSeen, [6]);
    });

    testWidgets('AC-222 foreground 재시도 → 재연결 중, 복구 → 연결됨, 30초 토스트 0개', (
      tester,
    ) async {
      await mountTab(tester);
      await tapStart(tester);
      expect(_lineText(tester), '연결됨');

      wsClient.onReconnectAttempt!(1);
      await tester.pump();
      expect(_lineText(tester), '재연결 중');
      expect(find.byType(SnackBar), findsNothing);

      wsClient.onReconnected!();
      await tester.pump();
      expect(_lineText(tester), '연결됨');

      for (var second = 0; second < 30; second++) {
        expect(find.byType(SnackBar), findsNothing, reason: 'snackbar at ${second}s');
        await tester.pump(const Duration(seconds: 1));
      }
      expect(find.byType(SnackBar), findsNothing);
    });

    testWidgets('AC-223 paused 동안 재시도 5번·복구 → 복귀 후 연결됨 하나, 토스트 0개', (
      tester,
    ) async {
      await mountTab(tester);
      await tapStart(tester);

      await _setLifecycle(AppLifecycleState.paused);
      for (var attempt = 1; attempt <= 5; attempt++) {
        wsClient.onReconnectAttempt!(attempt);
      }
      wsClient.onReconnected!();
      await tester.pump();

      await _setLifecycle(AppLifecycleState.resumed);
      await tester.pump();

      expect(find.byKey(LinkStatusLine.lineKey), findsOneWidget);
      expect(_lineText(tester), '연결됨');
      expect(find.byType(SnackBar), findsNothing);
      await expectNeverShown(tester, [_retryPrefix, _recovered]);
      expect(find.byType(SnackBar), findsNothing);
    });

    testWidgets('AC-224 영구 실패는 종료 토스트 정확히 1개, 세션 정지, 줄 없음', (tester) async {
      await mountTab(tester);
      await tapStart(tester);

      wsClient.onPermanentFailure!('x');
      await tester.pumpAndSettle();

      expect(find.byType(SnackBar), findsOneWidget);
      expect(find.text(_recoveryFailed), findsOneWidget);
      expect(micClient.stoppedSessions, ['mic-1']);
      expect(find.byKey(LinkStatusLine.lineKey), findsNothing);
    });

    testWidgets('AC-225 Stop 후 줄 없음, 세션 중 줄은 Target Language 아래·Stop 위', (
      tester,
    ) async {
      await mountTab(tester);
      await tapStart(tester);

      final line = tester.getRect(find.byKey(LinkStatusLine.lineKey));
      final target = tester.getRect(find.text('Target Language'));
      final stop = tester.getRect(find.widgetWithText(ElevatedButton, 'Stop'));
      expect(line.top, greaterThanOrEqualTo(target.bottom));
      expect(line.bottom, lessThanOrEqualTo(stop.top));
      expect(tester.takeException(), isNull);

      await tapStop(tester);
      expect(find.byKey(LinkStatusLine.lineKey), findsNothing);
    });

    testWidgets('AC-225 경계: Stop 뒤 다시 Start 하면 이전 연결됨이 남지 않는다', (
      tester,
    ) async {
      await mountTab(tester);
      await tapStart(tester);
      await tapStop(tester);

      wsClient.connectGate = Completer<void>();
      await tapStart(tester);
      expect(_lineText(tester), '재연결 중');

      wsClient.connectGate!.complete();
      await tester.pumpAndSettle();
      expect(_lineText(tester), '연결됨');
    });

    testWidgets('AC-226 onParked → 끊김, 이어서 재시도 → 재연결 중', (tester) async {
      await mountTab(tester);
      await tapStart(tester);
      expect(wsClient.onParked, isNotNull, reason: '두 탭 모양을 맞춰 onParked 를 넘긴다');

      wsClient.onParked!();
      await tester.pump();
      expect(_lineText(tester), '끊김');

      wsClient.onReconnectAttempt!(1);
      await tester.pump();
      expect(_lineText(tester), '재연결 중');
      expect(find.byType(SnackBar), findsNothing);
    });

    testWidgets('AC-226 경계: 첫 연결 중에 재시도가 먼저 오면 완료 뒤에도 재연결 중', (
      tester,
    ) async {
      await mountTab(tester);
      wsClient.connectGate = Completer<void>();
      await tapStart(tester);

      wsClient.onReconnectAttempt!(1);
      await tester.pump();
      wsClient.connectGate!.complete();
      await tester.pumpAndSettle();

      expect(_lineText(tester), '재연결 중');
    });

    testWidgets('AC-226 경계: 탭을 떠난 뒤 onParked 가 와도 예외가 없다', (tester) async {
      await mountTab(tester);
      await tapStart(tester);
      final onParked = wsClient.onParked!;

      await swipeAway(tester);
      onParked();
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
    });
  });
}
