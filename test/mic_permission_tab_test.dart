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
import 'package:mvp/listen_service.dart';
import 'package:mvp/mic_client.dart';
import 'package:mvp/mic_permission.dart';
import 'package:mvp/mic_server_tts_service.dart';
import 'package:mvp/mic_translation_tab.dart';
import 'package:mvp/node_ws_client.dart';
import 'package:mvp/provider/listen_service_provider.dart';
import 'package:mvp/provider/mic_client_provider.dart';
import 'package:mvp/provider/mic_permission_provider.dart';
import 'package:mvp/provider/mic_result_provider.dart';
import 'package:mvp/provider/node_ws_client_provider.dart';
import 'package:mvp/provider/screen_awake_provider.dart';
import 'package:mvp/provider/screen_change_provider.dart';
import 'package:mvp/provider/ws_client_provider.dart';
import 'package:mvp/screen_awake.dart';
import 'package:mvp/type.dart';
import 'package:mvp/ws_client.dart';

const String _needed = 'Microphone permission is needed to start translation.';
const String _off = 'Microphone permission is off. Allow it in Settings.';

const Map<String, Object?> _granted = {'granted': true};
const Map<String, Object?> _deniedAskAgain = {
  'granted': false,
  'cancelled': false,
  'canAskAgain': true,
};
const Map<String, Object?> _deniedForever = {
  'granted': false,
  'cancelled': false,
  'canAskAgain': false,
  'deniedBefore': true,
};
// DESIGN §6 row 4: dialog closed with Back before ever denying.
const Map<String, Object?> _backFromNever = {
  'granted': false,
  'cancelled': false,
  'canAskAgain': false,
  'canAskAgainBefore': false,
  'deniedBefore': false,
};
const Map<String, Object?> _cancelled = {
  'granted': false,
  'cancelled': true,
  'canAskAgain': false,
};

/// Records every permission platform call. [gate] holds the reply back;
/// [toThrow] wins over [reply].
class _FakeMicPermissionPlatform implements MicPermissionPlatform {
  Object? reply = _granted;
  Completer<Object?>? gate;
  Object? toThrow;
  int requestCalls = 0;
  int openSettingsCalls = 0;

  @override
  Future<Object?> requestMicPermission() async {
    requestCalls++;
    final pending = gate;
    if (pending != null) return pending.future;
    final error = toThrow;
    if (error != null) throw error;
    return reply;
  }

  @override
  Future<void> openAppSettings() async {
    openSettingsCalls++;
  }
}

/// Hands out session 'mic-1' at once, counts starts and records stops.
class _FakeMicClient extends MicClient {
  _FakeMicClient(super.config);

  int startCalls = 0;
  final List<String> stoppedSessions = <String>[];

  @override
  Future<void> startMic(
    StateController<AsyncValue<StartSessionResponse?>> resultController, {
    required String sourceLang,
    required String targetLang,
  }) async {
    startCalls++;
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

class _FakeNodeWs extends NodeWsClient {
  _FakeNodeWs() : super('http://127.0.0.1:1', null);

  @override
  Future<void> connect({
    required String sessionId,
    void Function(Object reason)? onSessionLost,
  }) async {}

  @override
  NodeWsClientStats get stats => NodeWsClientStats(
    sessionId: 'mic-1',
    connected: true,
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

class _FakeWsClient extends WsClient {
  _FakeWsClient() : super(clientId: () => null);

  @override
  bool get isConnected => true;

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
  }) async {}

  @override
  void setForeground(bool foreground) {}

  @override
  void stopReconnecting() {}

  @override
  Future<void> close() async {}
}

class _FakeAudioCapture extends AudioCaptureService {
  _FakeAudioCapture() : super(FlutterAudioCapture());

  int startCaptureCalls = 0;

  @override
  Future<void> initAudioCapture() async {}

  @override
  Future<void> startCapture(void Function(Uint8List data) onAudioFrame) async {
    startCaptureCalls++;
  }

  @override
  Future<void> stopCapture() async {}
}

class _FakeMicTts extends MicServerTtsService {
  _FakeMicTts(super.config, {required super.player});

  @override
  Future<void> stop() async {}
}

class _RecordingScreenPlatform implements ScreenAwakePlatform {
  @override
  Future<void> setKeepScreenOn(bool on) async {}
}

/// Records listen-service calls as `start:<wireName>` / `stop` / `status`.
class _FakeListenPlatform implements ListenServicePlatform {
  final List<String> calls = <String>[];

  int count(String call) => calls.where((c) => c == call).length;

  @override
  Future<bool> start(ListenServiceType type) async {
    calls.add('start:${type.wireName}');
    return true;
  }

  @override
  Future<void> stop() async {
    calls.add('stop');
  }

  @override
  Future<NotificationPermissionStatus> notificationPermissionStatus() async {
    calls.add('status');
    return NotificationPermissionStatus.granted;
  }
}

/// Delivers a lifecycle change through the `flutter/lifecycle` channel, the
/// way the engine does (same as mic_translation_tab_lifecycle_test.dart).
Future<void> _setLifecycle(AppLifecycleState state) async {
  await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .handlePlatformMessage(
        'flutter/lifecycle',
        const StringCodec().encodeMessage(state.toString()),
        (_) {},
      );
}

void main() {
  late _FakeMicPermissionPlatform permission;
  late _FakeMicClient micClient;
  late _FakeNodeWs nodeWs;
  late _FakeWsClient wsClient;
  late _FakeAudioCapture audioCapture;
  late _FakeMicTts micTts;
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
    permission = _FakeMicPermissionPlatform();
    micClient = _FakeMicClient(config);
    nodeWs = _FakeNodeWs();
    wsClient = _FakeWsClient();
    audioCapture = _FakeAudioCapture();
    micTts = _FakeMicTts(config, player: null);
    screenAwake = ScreenAwakeController(_RecordingScreenPlatform());
    listenPlatform = _FakeListenPlatform();
    listenService = ListenServiceController(listenPlatform);
  });

  // Inline: `Override` is not exported from the flutter_riverpod barrel.
  Widget hostFor(Widget child) => ProviderScope(
    overrides: [
      micPermissionProvider.overrideWithValue(MicPermissionGate(permission)),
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

  Finder startButton() => find.widgetWithText(ElevatedButton, 'Start');

  /// Tap and let everything settle. Only for replies that are not held back:
  /// the Starting... spinner never settles.
  Future<void> tapStart(WidgetTester tester) async {
    await tester.tap(startButton());
    await tester.pumpAndSettle();
  }

  ScreenState? flowStatus(ProviderContainer container) =>
      container.read(micScreenFlowProvider).value?.status;

  testWidgets('AC-6 허용이면 권한 요청 1회 뒤 세션·캡처가 시작되고 안내가 없다', (tester) async {
    permission.reply = _granted;
    final container = await mountTab(tester);

    await tapStart(tester);

    expect(permission.requestCalls, 1);
    expect(micClient.startCalls, 1);
    expect(audioCapture.startCaptureCalls, 1);
    expect(flowStatus(container), ScreenState.succeed);
    expect(find.text(_needed), findsNothing);
    expect(find.text(_off), findsNothing);
    expect(find.byType(SnackBarAction), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('AC-7 권한 응답 대기 중에는 세션을 요청하지 않고 Starting... 이 보인다', (
    tester,
  ) async {
    permission.gate = Completer<Object?>();
    await mountTab(tester);

    await tester.tap(startButton());
    await tester.pump();

    expect(permission.requestCalls, 1);
    expect(micClient.startCalls, 0);
    expect(audioCapture.startCaptureCalls, 0);
    expect(find.text('Starting...'), findsOneWidget);

    // Boundary: the button is disabled while waiting, so a second tap does
    // not ask again.
    await tester.tap(find.byType(ElevatedButton).first, warnIfMissed: false);
    await tester.pump();
    expect(permission.requestCalls, 1);
    expect(micClient.startCalls, 0);

    // Let the held Start finish so nothing is left hanging.
    permission.gate!.complete(_deniedAskAgain);
    await tester.pumpAndSettle();
  });

  testWidgets('AC-8 대기 중 허용되면 Start 를 다시 누르지 않아도 세션이 시작된다', (tester) async {
    permission.gate = Completer<Object?>();
    final container = await mountTab(tester);

    await tester.tap(startButton());
    await tester.pump();
    expect(micClient.startCalls, 0);

    permission.gate!.complete(_granted);
    await tester.pumpAndSettle();

    expect(permission.requestCalls, 1);
    expect(micClient.startCalls, 1);
    expect(audioCapture.startCaptureCalls, 1);
    expect(flowStatus(container), ScreenState.succeed);
    expect(tester.takeException(), isNull);
  });

  testWidgets('AC-9 한 번 거부면 US-1 문구 SnackBar 이고 설정 버튼이 없다', (tester) async {
    permission.reply = _deniedAskAgain;
    await mountTab(tester);

    await tapStart(tester);

    expect(find.text(_needed), findsOneWidget);
    expect(find.text(_off), findsNothing);
    expect(find.byType(SnackBarAction), findsNothing);
  });

  for (final (label, reply) in <(String, Map<String, Object?>)>[
    ('한 번 거부', _deniedAskAgain),
    ('영구 거부', _deniedForever),
  ]) {
    testWidgets('AC-10 $label 이면 세션·캡처 0회, 예외 없음', (tester) async {
      permission.reply = reply;
      await mountTab(tester);

      await tapStart(tester);

      expect(permission.requestCalls, 1);
      expect(micClient.startCalls, 0);
      expect(audioCapture.startCaptureCalls, 0);
      expect(micClient.stoppedSessions, isEmpty);
      expect(tester.takeException(), isNull);
    });

    testWidgets('AC-11 $label 이면 대기 화면 그대로, 버튼이 다시 눌린다', (tester) async {
      permission.reply = reply;
      final container = await mountTab(tester);

      await tapStart(tester);

      expect(find.text('Starting...'), findsNothing);
      final button = tester.widget<ElevatedButton>(startButton());
      expect(button.onPressed, isNotNull);
      expect(flowStatus(container), ScreenState.waiting);
      expect(container.read(micResultProvider).value, isNull);
      expect(container.read(micResultProvider).isLoading, isFalse);
    });
  }

  testWidgets('AC-12 영구 거부면 US-2 문구와 Settings 버튼이 보인다', (tester) async {
    permission.reply = _deniedForever;
    await mountTab(tester);

    await tapStart(tester);

    expect(find.text(_off), findsOneWidget);
    expect(find.text(_needed), findsNothing);
    expect(find.byType(SnackBarAction), findsOneWidget);
    expect(find.widgetWithText(SnackBarAction, 'Settings'), findsOneWidget);
  });

  testWidgets('AC-13 Settings 버튼을 누르면 앱 설정을 1회 열고 세션은 시작하지 않는다', (
    tester,
  ) async {
    permission.reply = _deniedForever;
    await mountTab(tester);
    await tapStart(tester);

    await tester.tap(find.widgetWithText(SnackBarAction, 'Settings'));
    await tester.pumpAndSettle();

    expect(permission.openSettingsCalls, 1);
    expect(permission.requestCalls, 1);
    expect(micClient.startCalls, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('AC-14 설정에서 돌아와도 자동 시작하지 않고, 다시 Start 하면 시작된다', (
    tester,
  ) async {
    addTearDown(() => _setLifecycle(AppLifecycleState.resumed));
    permission.reply = _deniedForever;
    final container = await mountTab(tester);
    await tapStart(tester);
    expect(find.widgetWithText(SnackBarAction, 'Settings'), findsOneWidget);

    await _setLifecycle(AppLifecycleState.paused);
    await tester.pump();
    // The user allowed it in Settings while away.
    permission.reply = _granted;
    await _setLifecycle(AppLifecycleState.resumed);
    await tester.pumpAndSettle();

    expect(micClient.startCalls, 0);
    expect(permission.requestCalls, 1);
    expect(flowStatus(container), ScreenState.waiting);

    await tapStart(tester);

    expect(permission.requestCalls, 2);
    expect(micClient.startCalls, 1);
    expect(flowStatus(container), ScreenState.succeed);
    expect(tester.takeException(), isNull);
  });

  for (final (label, error) in <(String, Object)>[
    ('PlatformException', PlatformException(code: 'boom')),
    ('MissingPluginException', MissingPluginException('no handler')),
  ]) {
    testWidgets('AC-15 권한 확인이 $label 을 던지면 US-1 안내, 세션 0회, 예외 없음', (
      tester,
    ) async {
      permission.toThrow = error;
      final container = await mountTab(tester);

      await tapStart(tester);

      expect(find.text(_needed), findsOneWidget);
      expect(find.byType(SnackBarAction), findsNothing);
      expect(micClient.startCalls, 0);
      expect(audioCapture.startCaptureCalls, 0);
      expect(flowStatus(container), ScreenState.waiting);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('AC-16 권한 대기 중 탭이 사라지면 허용돼도 세션을 요청하지 않는다', (tester) async {
    permission.gate = Completer<Object?>();
    await mountTab(tester);

    await tester.tap(startButton());
    await tester.pump();
    expect(permission.requestCalls, 1);

    // Same ProviderScope, different child: only the tab is disposed.
    await tester.pumpWidget(hostFor(const SizedBox.shrink()));
    await tester.pumpAndSettle();

    permission.gate!.complete(_granted);
    await tester.pumpAndSettle();

    expect(micClient.startCalls, 0);
    expect(micClient.stoppedSessions, isEmpty);
    expect(audioCapture.startCaptureCalls, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('AC-16 권한 대기 중 탭이 사라진 뒤 거부돼도 예외가 없다', (tester) async {
    permission.gate = Completer<Object?>();
    await mountTab(tester);

    await tester.tap(startButton());
    await tester.pump();

    await tester.pumpWidget(hostFor(const SizedBox.shrink()));
    await tester.pumpAndSettle();

    permission.gate!.complete(_deniedForever);
    await tester.pumpAndSettle();

    expect(micClient.startCalls, 0);
    expect(find.text(_off), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('AC-17 거부면 알림 상태를 조회하지 않아 안내가 권한 안내 하나뿐이다', (tester) async {
    permission.reply = _deniedAskAgain;
    await mountTab(tester);

    await tapStart(tester);

    expect(listenPlatform.count('status'), 0);
    expect(find.byType(SnackBar), findsOneWidget);
    expect(find.text(_needed), findsOneWidget);
  });

  testWidgets('AC-17 허용이면 알림 상태 조회가 그대로 일어난다', (tester) async {
    permission.reply = _granted;
    await mountTab(tester);

    await tapStart(tester);

    expect(listenPlatform.count('status'), greaterThanOrEqualTo(1));
  });

  testWidgets('AC-18 취소(빈 결과)면 US-1 안내, 설정 버튼 없음, 세션 0회', (tester) async {
    permission.reply = _cancelled;
    await mountTab(tester);

    await tapStart(tester);

    expect(find.text(_needed), findsOneWidget);
    expect(find.text(_off), findsNothing);
    expect(find.byType(SnackBarAction), findsNothing);
    expect(micClient.startCalls, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('경계: 거부 뒤 다시 Start 하면 권한을 다시 묻는다', (tester) async {
    permission.reply = _deniedAskAgain;
    await mountTab(tester);

    await tapStart(tester);
    await tapStart(tester);

    expect(permission.requestCalls, 2);
    expect(micClient.startCalls, 0);
  });

  testWidgets('AC-25 뒤로 가기(한 번도 거부 안 함)면 US-1 안내, 설정 버튼 없음, 세션 0회', (
    tester,
  ) async {
    permission.reply = _backFromNever;
    final container = await mountTab(tester);

    await tapStart(tester);

    expect(find.text(_needed), findsOneWidget);
    expect(find.text(_off), findsNothing);
    expect(find.byType(SnackBarAction), findsNothing);
    expect(permission.requestCalls, 1);
    expect(micClient.startCalls, 0);
    expect(audioCapture.startCaptureCalls, 0);
    expect(flowStatus(container), ScreenState.waiting);
    expect(tester.takeException(), isNull);
  });

  testWidgets('AC-26 뒤로 가기 뒤 다시 Start 하면 권한을 다시 묻고 설정 버튼은 끝내 없다', (
    tester,
  ) async {
    permission.reply = _backFromNever;
    await mountTab(tester);

    await tapStart(tester);
    expect(find.byType(SnackBarAction), findsNothing);

    await tapStart(tester);

    expect(permission.requestCalls, 2);
    expect(micClient.startCalls, 0);
    expect(audioCapture.startCaptureCalls, 0);
    expect(find.byType(SnackBarAction), findsNothing);
    expect(find.text(_off), findsNothing);
    expect(permission.openSettingsCalls, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('AC-27 영구 거부 Settings 안내는 persist=false 이고 4초 뒤 사라진다', (
    tester,
  ) async {
    permission.reply = _deniedForever;
    await mountTab(tester);

    await tapStart(tester);

    expect(find.text(_off), findsOneWidget);
    expect(find.widgetWithText(SnackBarAction, 'Settings'), findsOneWidget);
    expect(tester.widget<SnackBar>(find.byType(SnackBar)).persist, isFalse);

    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();

    expect(find.text(_off), findsNothing);
    expect(find.byType(SnackBarAction), findsNothing);
    expect(find.byType(SnackBar), findsNothing);
    expect(permission.openSettingsCalls, 0);
    expect(micClient.startCalls, 0);
    expect(tester.takeException(), isNull);
  });

  for (final (label, reply, message) in <(String, Map<String, Object?>, String)>[
    ('한 번 거부', _deniedAskAgain, _needed),
    ('영구 거부', _deniedForever, _off),
  ]) {
    testWidgets('AC-28 $label 안내는 3초엔 보이고 5초엔 사라진다', (tester) async {
      permission.reply = reply;
      await mountTab(tester);

      await tapStart(tester);

      await tester.pump(const Duration(seconds: 3));
      expect(find.text(message), findsOneWidget);

      await tester.pump(const Duration(seconds: 2));
      await tester.pumpAndSettle();
      expect(find.text(message), findsNothing);
      expect(find.byType(SnackBar), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('AC-28 영구 거부 안내가 떠 있는 3초 시점에 Settings 를 누르면 앱 설정을 1회 연다', (
    tester,
  ) async {
    permission.reply = _deniedForever;
    await mountTab(tester);

    await tapStart(tester);
    await tester.pump(const Duration(seconds: 3));
    expect(find.text(_off), findsOneWidget);

    await tester.tap(find.widgetWithText(SnackBarAction, 'Settings'));
    await tester.pumpAndSettle();

    expect(permission.openSettingsCalls, 1);
    expect(micClient.startCalls, 0);

    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
    expect(find.text(_off), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
