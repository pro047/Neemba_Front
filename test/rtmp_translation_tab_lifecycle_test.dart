import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mvp/api_config.dart';
import 'package:mvp/link_status.dart';
import 'package:mvp/listen_service.dart';
import 'package:mvp/mic_server_tts_service.dart';
import 'package:mvp/provider/listen_service_provider.dart';
import 'package:mvp/provider/rest_client_provider.dart';
import 'package:mvp/provider/screen_awake_provider.dart';
import 'package:mvp/provider/screen_change_provider.dart';
import 'package:mvp/provider/ws_client_provider.dart';
import 'package:mvp/rest_client.dart';
import 'package:mvp/rtmp_translation_tab.dart';
import 'package:mvp/screen_awake.dart';
import 'package:mvp/type.dart';
import 'package:mvp/ws_client.dart';

/// Hands out session 'rtmp-1' at once and records stops.
class _FakeRestClient extends RestClient {
  _FakeRestClient(super.config);

  final List<String> stoppedSessions = <String>[];

  @override
  Future<void> startSession(
    StateController<AsyncValue<StartSessionResponse?>> resultController, {
    required String sourceLang,
    required String targetLang,
  }) async {
    resultController.state = AsyncValue.data(
      StartSessionResponse(
        sessionId: 'rtmp-1',
        webSocketUrl: 'ws://127.0.0.1:1/ws',
      ),
    );
  }

  @override
  Future<void> stopSession(String sessionId) async {
    stoppedSessions.add(sessionId);
  }
}

/// Captures the callbacks the tab hands to the retry loop so a test can fire
/// them, and records what the tab tells it about the foreground.
class _FakeWsClient extends WsClient {
  _FakeWsClient() : super(clientId: () => null);

  bool throwOnConnect = false;
  int connectCalls = 0;
  final List<bool> foregroundCalls = <bool>[];
  void Function(int attempt)? onReconnectAttempt;
  void Function()? onReconnected;
  void Function(Object error)? onPermanentFailure;
  void Function()? onParked;

  /// The maxRetries of every connectWithRetry call, in order.
  final List<int?> maxRetriesSeen = <int?>[];

  /// While set and not completed, the first connect is still in flight.
  Completer<void>? connectGate;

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
  void stopReconnecting() {}

  @override
  Future<void> close() async {}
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
  Completer<void>? statusGate;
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
    final gate = statusGate;
    if (gate != null) {
      await gate.future;
    }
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

/// The text on the link status line, or null when no line is on screen.
String? _lineText(WidgetTester tester) {
  final finder = find.byKey(LinkStatusLine.lineKey);
  if (finder.evaluate().isEmpty) return null;
  final text = tester.widget<Text>(finder);
  return text.data ?? text.textSpan?.toPlainText();
}

/// The dot's fill color as ARGB, or null when no dot is on screen.
int? _dotArgb(WidgetTester tester) {
  final finder = find.byKey(LinkStatusLine.dotKey);
  if (finder.evaluate().isEmpty) return null;
  final decoration =
      tester.widget<Container>(finder).decoration as BoxDecoration;
  return decoration.color?.toARGB32();
}

/// Exactly one status line on screen, showing [label] next to a [color] dot.
void _expectLine(
  WidgetTester tester,
  String label,
  Color color, {
  String? reason,
}) {
  expect(find.byKey(LinkStatusLine.lineKey), findsOneWidget, reason: reason);
  expect(find.byKey(LinkStatusLine.dotKey), findsOneWidget, reason: reason);
  expect(_lineText(tester), label, reason: reason);
  expect(_dotArgb(tester), color.toARGB32(), reason: reason);
  for (final korean in const ['연결됨', '재연결 중', '끊김']) {
    expect(find.text(korean), findsNothing, reason: reason);
  }
}

/// Pumps 1s at a time for [seconds] so queued snackbars (4s each) get their
/// turn, and fails the moment any snackbar is on screen.
Future<void> _expectNoSnackBarFor(WidgetTester tester, {int seconds = 30}) async {
  for (var second = 0; second < seconds; second++) {
    expect(find.byType(SnackBar), findsNothing, reason: 'snackbar at ${second}s');
    await tester.pump(const Duration(seconds: 1));
  }
  expect(find.byType(SnackBar), findsNothing, reason: 'snackbar at ${seconds}s');
}

void main() {
  late _FakeRestClient restClient;
  late _FakeWsClient wsClient;
  late _RecordingPlatform platform;
  late ScreenAwakeController screenAwake;
  late MicServerTtsService tts;
  late _FakeListenPlatform listenPlatform;
  late ListenServiceController listenService;

  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    dotenv.loadFromString(envString: 'HOST=http://127.0.0.1:1');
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
    restClient = _FakeRestClient(ApiConfig.local());
    wsClient = _FakeWsClient();
    platform = _RecordingPlatform();
    screenAwake = ScreenAwakeController(platform);
    tts = MicServerTtsService(ApiConfig.local());
    listenPlatform = _FakeListenPlatform();
    listenService = ListenServiceController(listenPlatform);
  });

  // Inline: `Override` is not exported from the flutter_riverpod barrel.
  Widget hostFor(Widget child) => ProviderScope(
    overrides: [
      restClientProvider.overrideWithValue(restClient),
      rtmpWsClientProvider.overrideWithValue(wsClient),
      screenAwakeProvider.overrideWithValue(screenAwake),
      listenServiceProvider.overrideWithValue(listenService),
    ],
    child: MaterialApp(home: Scaffold(body: child)),
  );

  Future<ProviderContainer> mountTab(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(hostFor(RtmpTranslationTab(service: tts)));
    return ProviderScope.containerOf(
      tester.element(find.byType(RtmpTranslationTab)),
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

  testWidgets('AC-11 Start에서 화면 유지를 켜고 Stop에서 끈다', (tester) async {
    await mountTab(tester);
    expect(platform.calls, isEmpty);

    await tapStart(tester);
    expect(platform.calls, [true]);
    expect(screenAwake.isHeld, isTrue);

    await tester.tap(find.widgetWithText(ElevatedButton, 'Stop'));
    await tester.pumpAndSettle();

    expect(platform.calls, [true, false]);
    expect(screenAwake.isHeld, isFalse);
    expect(restClient.stoppedSessions, ['rtmp-1']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('AC-12 세션 중 탭을 떠나면 화면 유지를 끈다', (tester) async {
    await mountTab(tester);
    await tapStart(tester);
    expect(platform.calls, [true]);

    await swipeAway(tester);

    expect(platform.calls, [true, false]);
    expect(screenAwake.isHeld, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('AC-13 재연결 포기(giveup)에서 화면 유지를 끈다', (tester) async {
    final container = await mountTab(tester);
    await tapStart(tester);
    expect(platform.calls, [true]);

    wsClient.onPermanentFailure!('x');
    await tester.pumpAndSettle();

    expect(platform.calls, [true, false]);
    expect(screenAwake.isHeld, isFalse);
    expect(
      container.read(rtmpScreenFlowProvider).value?.status,
      ScreenState.waiting,
    );
    expect(find.text('Connection lost. Tap Start to try again.'), findsOneWidget);
  });

  for (final code in const [kWsSessionEnded, kWsSessionNotFound]) {
    testWidgets('서버가 세션을 끝내면($code) 종료 안내를 보여준다', (tester) async {
      await mountTab(tester);
      await tapStart(tester);

      wsClient.onPermanentFailure!(WsSessionOver(code));
      await tester.pumpAndSettle();

      expect(find.byType(SnackBar), findsOneWidget);
      expect(
        find.text('Translation has ended. Tap Start to begin again.'),
        findsOneWidget,
      );
      expect(find.widgetWithText(ElevatedButton, 'Start'), findsOneWidget);
    });
  }

  testWidgets('AC-14 첫 연결 실패에서 화면 유지를 끈다', (tester) async {
    wsClient.throwOnConnect = true;
    await mountTab(tester);

    await tapStart(tester);

    expect(platform.calls, [true, false]);
    expect(screenAwake.isHeld, isFalse);
    expect(find.text("Couldn't start translation. Please try again."), findsOneWidget);
    expect(restClient.stoppedSessions, ['rtmp-1']);
  });

  testWidgets('AC-15 생명주기를 WsClient.setForeground로 전달한다', (tester) async {
    // Without a running listen service the tab keeps the M1 behaviour; with
    // one, paused stays foreground (AC-112).
    listenPlatform.startResult = false;
    await mountTab(tester);
    await tapStart(tester);

    await _setLifecycle(AppLifecycleState.paused);
    expect(wsClient.foregroundCalls.last, isFalse);

    await _setLifecycle(AppLifecycleState.resumed);
    await tester.pump();
    expect(wsClient.foregroundCalls.last, isTrue);
  });

  group('경계', () {
    testWidgets('initState에서 현재 생명주기(테스트 시작은 null → foreground)로 맞춘다', (
      tester,
    ) async {
      await mountTab(tester);

      expect(wsClient.foregroundCalls, [true]);
    });

    testWidgets('inactive도 비-foreground로 전달한다', (tester) async {
      await mountTab(tester);

      await _setLifecycle(AppLifecycleState.inactive);
      expect(wsClient.foregroundCalls.last, isFalse);

      await _setLifecycle(AppLifecycleState.resumed);
      await tester.pump();
      expect(wsClient.foregroundCalls.last, isTrue);
    });

    testWidgets('세션 없이 탭을 떠나면 플랫폼을 건드리지 않는다', (tester) async {
      await mountTab(tester);
      await swipeAway(tester);

      expect(platform.calls, isEmpty);
      expect(tester.takeException(), isNull);
    });

    testWidgets('Stop 뒤 다시 Start하면 다시 켠다', (tester) async {
      await mountTab(tester);
      await tapStart(tester);
      await tester.tap(find.widgetWithText(ElevatedButton, 'Stop'));
      await tester.pumpAndSettle();

      await tapStart(tester);

      expect(platform.calls, [true, false, true]);
      expect(screenAwake.isHeld, isTrue);
    });

    testWidgets('탭을 떠난 뒤의 생명주기 변화는 WsClient에 전달하지 않는다', (tester) async {
      await mountTab(tester);
      await swipeAway(tester);
      final before = List<bool>.of(wsClient.foregroundCalls);

      await _setLifecycle(AppLifecycleState.inactive);
      await _setLifecycle(AppLifecycleState.resumed);
      await tester.pump();

      expect(wsClient.foregroundCalls, before, reason: 'dispose에서 removeObserver');
    });
  });

  group('화면 끈 채 듣기 (fgs-listen)', () {
    Future<void> tapStop(WidgetTester tester) async {
      await tester.tap(find.widgetWithText(ElevatedButton, 'Stop'));
      await tester.pumpAndSettle();
    }

    testWidgets('AC-108 Start에서 mediaPlayback 서비스를 띄우고 Stop에서 내린다', (
      tester,
    ) async {
      await mountTab(tester);
      await tapStart(tester);

      expect(listenPlatform.count('start:mediaPlayback'), 1);
      expect(listenPlatform.count('start:microphoneMediaPlayback'), 0);
      expect(listenPlatform.count('stop'), 0);
      expect(listenService.isHeld, isTrue);
      expect(listenService.isRunning, isTrue);

      await tapStop(tester);

      expect(listenPlatform.count('start:mediaPlayback'), 1);
      expect(listenPlatform.count('stop'), 1);
      expect(listenService.isHeld, isFalse);
      expect(listenService.isRunning, isFalse);
      expect(tester.takeException(), isNull);
    });

    testWidgets('AC-108 경계: Stop 뒤 다시 Start하면 다시 띄운다', (tester) async {
      await mountTab(tester);
      await tapStart(tester);
      await tapStop(tester);
      await tapStart(tester);

      expect(listenPlatform.count('start:mediaPlayback'), 2);
      expect(listenPlatform.count('stop'), 1);
      expect(listenService.isRunning, isTrue);
    });

    testWidgets('AC-109 세션 중 탭을 떠나면 서비스를 내린다', (tester) async {
      await mountTab(tester);
      await tapStart(tester);

      await swipeAway(tester);

      expect(listenPlatform.count('start:mediaPlayback'), 1);
      expect(listenPlatform.count('stop'), 1);
      expect(listenService.isHeld, isFalse);
      expect(tester.takeException(), isNull);
    });

    testWidgets('AC-109 경계: start 응답 전에 탭을 떠나도 stop이 start 뒤에 나간다', (
      tester,
    ) async {
      listenPlatform.startGate = Completer<void>();
      await mountTab(tester);
      await tapStart(tester);
      expect(listenService.isRunning, isFalse, reason: '응답 전');

      await swipeAway(tester);
      listenPlatform.startGate!.complete();
      await tester.pumpAndSettle();

      final serviceCalls =
          listenPlatform.calls.where((c) => c != 'status').toList();
      expect(serviceCalls, ['start:mediaPlayback', 'stop']);
      expect(listenService.isRunning, isFalse);
      expect(listenService.isHeld, isFalse);
      expect(tester.takeException(), isNull);
    });

    testWidgets('AC-110 재연결 포기(giveup)에서 서비스를 내린다', (tester) async {
      await mountTab(tester);
      await tapStart(tester);

      wsClient.onPermanentFailure!('x');
      await tester.pumpAndSettle();

      expect(listenPlatform.count('stop'), 1);
      expect(listenService.isHeld, isFalse);
      expect(listenService.isRunning, isFalse);
    });

    testWidgets('AC-111 첫 연결 실패에서 start와 stop이 한 번씩 짝을 이룬다', (tester) async {
      wsClient.throwOnConnect = true;
      await mountTab(tester);

      await tapStart(tester);

      expect(listenPlatform.count('start:mediaPlayback'), 1);
      expect(listenPlatform.count('stop'), 1);
      expect(listenService.isHeld, isFalse);
      expect(find.text("Couldn't start translation. Please try again."), findsOneWidget);
    });

    testWidgets('AC-112 서비스 실행 중이면 paused에서도 WsClient를 foreground로 둔다', (
      tester,
    ) async {
      await mountTab(tester);
      await tapStart(tester);
      expect(listenService.isRunning, isTrue);

      await _setLifecycle(AppLifecycleState.paused);
      expect(wsClient.foregroundCalls.last, isTrue);

      await _setLifecycle(AppLifecycleState.inactive);
      expect(wsClient.foregroundCalls.last, isTrue);

      // Lifecycle state outlives the test; leave it foreground for the next.
      await _setLifecycle(AppLifecycleState.resumed);
      await tester.pump();
      expect(wsClient.foregroundCalls.last, isTrue);
    });

    testWidgets('AC-112 경계: start 응답이 paused 뒤에 와도 foreground로 다시 맞춘다', (
      tester,
    ) async {
      listenPlatform.startGate = Completer<void>();
      await mountTab(tester);
      await tapStart(tester);

      await _setLifecycle(AppLifecycleState.paused);
      expect(wsClient.foregroundCalls.last, isFalse, reason: '아직 서비스가 없다');

      listenPlatform.startGate!.complete();
      await tester.pump();
      expect(listenService.isRunning, isTrue);
      expect(wsClient.foregroundCalls.last, isTrue, reason: 'start 응답 뒤 _syncWsForeground');

      await _setLifecycle(AppLifecycleState.resumed);
      await tester.pump();
    });

    testWidgets('AC-112 경계: Stop 뒤 paused는 다시 비-foreground(park)다', (tester) async {
      await mountTab(tester);
      await tapStart(tester);
      await tapStop(tester);

      await _setLifecycle(AppLifecycleState.paused);
      expect(wsClient.foregroundCalls.last, isFalse);

      await _setLifecycle(AppLifecycleState.resumed);
      await tester.pump();
      expect(wsClient.foregroundCalls.last, isTrue);
    });

    testWidgets('AC-113 서비스 시작 실패면 paused에서 지금처럼 park한다', (tester) async {
      listenPlatform.startResult = false;
      await mountTab(tester);
      await tapStart(tester);
      expect(listenService.isRunning, isFalse);
      expect(listenService.isHeld, isTrue);

      await _setLifecycle(AppLifecycleState.paused);
      expect(wsClient.foregroundCalls.last, isFalse);

      await _setLifecycle(AppLifecycleState.resumed);
      await tester.pump();
      expect(wsClient.foregroundCalls.last, isTrue);
    });

    testWidgets('AC-114 알림 거부면 첫 Start에만 안내하고 세션은 시작한다', (tester) async {
      listenPlatform.permission = NotificationPermissionStatus.denied;
      final container = await mountTab(tester);

      await tapStart(tester);
      expect(find.text(kNotificationPermissionNotice), findsOneWidget);
      expect(
        container.read(rtmpScreenFlowProvider).value?.status,
        ScreenState.succeed,
      );
      expect(listenPlatform.count('start:mediaPlayback'), 1);
      expect(listenPlatform.count('status'), greaterThanOrEqualTo(1));

      await tapStop(tester);
      await tester.pump(const Duration(seconds: 10));
      await tester.pumpAndSettle();
      expect(find.text(kNotificationPermissionNotice), findsNothing);

      await tapStart(tester);
      expect(find.text(kNotificationPermissionNotice), findsNothing, reason: '앱 실행당 한 번');
      expect(
        container.read(rtmpScreenFlowProvider).value?.status,
        ScreenState.succeed,
      );
      expect(listenPlatform.count('start:mediaPlayback'), 2);
    });

    testWidgets('AC-114 알림 허용이면 안내가 없다', (tester) async {
      listenPlatform.permission = NotificationPermissionStatus.granted;
      await mountTab(tester);

      await tapStart(tester);

      expect(listenPlatform.count('status'), greaterThanOrEqualTo(1));
      expect(find.text(kNotificationPermissionNotice), findsNothing);
      expect(listenPlatform.count('start:mediaPlayback'), 1);
    });

    testWidgets('AC-114 권한 상태를 모르면(unavailable) 안내가 없다', (tester) async {
      listenPlatform.permission = NotificationPermissionStatus.unavailable;
      await mountTab(tester);

      await tapStart(tester);

      expect(listenPlatform.count('status'), greaterThanOrEqualTo(1));
      expect(find.text(kNotificationPermissionNotice), findsNothing);
    });

    testWidgets('AC-114 경계: 다른 탭이 이미 안내했으면 이 탭도 안내하지 않는다', (
      tester,
    ) async {
      listenPlatform.permission = NotificationPermissionStatus.denied;
      // The MIC tab shares this controller; it already showed the notice.
      expect(
        listenService.claimNotificationNotice(NotificationPermissionStatus.denied),
        isTrue,
      );
      await mountTab(tester);

      await tapStart(tester);

      expect(find.text(kNotificationPermissionNotice), findsNothing);
      expect(listenPlatform.count('start:mediaPlayback'), 1);
    });

    testWidgets('AC-114 경계: 상태 응답 전에 탭을 떠나면 안내 기회를 소비하지 않는다', (
      tester,
    ) async {
      listenPlatform.permission = NotificationPermissionStatus.denied;
      listenPlatform.statusGate = Completer<void>();
      await mountTab(tester);

      await tester.tap(find.widgetWithText(ElevatedButton, 'Start'));
      await swipeAway(tester);
      listenPlatform.statusGate!.complete();
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(
        listenService.claimNotificationNotice(NotificationPermissionStatus.denied),
        isTrue,
        reason: 'unmount 뒤에는 claim하지 않는다',
      );
    });

    testWidgets('AC-115 세션 없이 마운트·스와이프하면 서비스를 건드리지 않는다', (tester) async {
      await mountTab(tester);
      await swipeAway(tester);

      expect(
        listenPlatform.calls.where((c) => c.startsWith('start:') || c == 'stop'),
        isEmpty,
      );
      expect(listenService.isHeld, isFalse);
      expect(tester.takeException(), isNull);
    });
  });

  group('연결 상태 줄 (link-status)', () {
    Future<void> tapStop(WidgetTester tester) async {
      await tester.tap(find.widgetWithText(ElevatedButton, 'Stop'));
      await tester.pumpAndSettle();
    }

    // link-status-dot: '줄 없음'·'재연결 중'(starting)·'연결됨' 기대를 PRD 표대로 바꿨다.
    testWidgets('AC-212 Start 전 회색 Not connected → 첫 연결 중 Not connected → 완료 후 Live, 무기한 예산', (
      tester,
    ) async {
      await mountTab(tester);
      _expectLine(tester, 'NOT CONNECTED', Colors.grey, reason: 'Start 전');

      wsClient.connectGate = Completer<void>();
      await tapStart(tester);
      _expectLine(tester, 'NOT CONNECTED', Colors.grey, reason: '첫 연결 완료 전');

      wsClient.connectGate!.complete();
      await tester.pumpAndSettle();
      _expectLine(tester, 'LIVE', Colors.green);

      expect(wsClient.maxRetriesSeen, [null], reason: 'kWsRetryUnlimited');
      expect(wsClient.maxRetriesSeen, [kWsRetryUnlimited]);
    });

    testWidgets('AC-213 재시도 → Reconnecting, 복구 → Live, 30초 동안 토스트 0개', (
      tester,
    ) async {
      await mountTab(tester);
      await tapStart(tester);
      _expectLine(tester, 'LIVE', Colors.green);

      wsClient.onReconnectAttempt!(1);
      await tester.pump();
      _expectLine(tester, 'RECONNECTING', Colors.amber);
      expect(find.byType(SnackBar), findsNothing);

      wsClient.onReconnected!();
      await tester.pump();
      _expectLine(tester, 'LIVE', Colors.green);

      await _expectNoSnackBarFor(tester);
      _expectLine(tester, 'LIVE', Colors.green);
    });

    testWidgets('AC-214 13·20번째 시도에도 세션이 살아 있고 토스트·n/12 가 없다', (
      tester,
    ) async {
      final container = await mountTab(tester);
      await tapStart(tester);

      wsClient.onReconnectAttempt!(13);
      await tester.pump();
      wsClient.onReconnectAttempt!(20);
      await tester.pump();

      expect(
        container.read(rtmpScreenFlowProvider).value?.status,
        ScreenState.succeed,
      );
      _expectLine(tester, 'RECONNECTING', Colors.amber);
      expect(find.byType(SnackBar), findsNothing);
      expect(find.textContaining('/12'), findsNothing);
      expect(restClient.stoppedSessions, isEmpty);
      await _expectNoSnackBarFor(tester, seconds: 5);
    });

    testWidgets('AC-215 AC-308 영구 실패는 종료 토스트 정확히 1개, 대기 화면, 회색 Not connected', (
      tester,
    ) async {
      final container = await mountTab(tester);
      await tapStart(tester);

      wsClient.onPermanentFailure!('x');
      await tester.pumpAndSettle();

      expect(find.byType(SnackBar), findsOneWidget);
      expect(find.text('Connection lost. Tap Start to try again.'), findsOneWidget);
      expect(
        container.read(rtmpScreenFlowProvider).value?.status,
        ScreenState.waiting,
      );
      // The session was Live when it failed; the waiting screen must not
      // inherit that.
      _expectLine(tester, 'NOT CONNECTED', Colors.grey);
      expect(find.widgetWithText(ElevatedButton, 'Start'), findsOneWidget);
    });

    testWidgets('AC-308 첫 연결 실패(throwOnConnect) 뒤 대기 화면에 회색 Not connected', (
      tester,
    ) async {
      wsClient.throwOnConnect = true;
      final container = await mountTab(tester);
      await tapStart(tester);

      expect(
        container.read(rtmpScreenFlowProvider).value?.status,
        ScreenState.waiting,
      );
      expect(find.text("Couldn't start translation. Please try again."), findsOneWidget);
      _expectLine(tester, 'NOT CONNECTED', Colors.grey);
    });

    testWidgets('AC-308 경계: Reconnecting 중 영구 실패해도 대기 화면은 회색 Not connected', (
      tester,
    ) async {
      final container = await mountTab(tester);
      await tapStart(tester);
      wsClient.onReconnectAttempt!(3);
      await tester.pump();
      _expectLine(tester, 'RECONNECTING', Colors.amber);

      wsClient.onPermanentFailure!('x');
      await tester.pumpAndSettle();

      expect(
        container.read(rtmpScreenFlowProvider).value?.status,
        ScreenState.waiting,
      );
      _expectLine(tester, 'NOT CONNECTED', Colors.grey);
    });

    testWidgets('AC-216 paused 동안 재시도 8번·복구 → 복귀 후 Live 하나, 토스트 0개', (
      tester,
    ) async {
      await mountTab(tester);
      await tapStart(tester);

      await _setLifecycle(AppLifecycleState.paused);
      for (var attempt = 1; attempt <= 8; attempt++) {
        wsClient.onReconnectAttempt!(attempt);
      }
      wsClient.onReconnected!();
      await tester.pump();

      await _setLifecycle(AppLifecycleState.resumed);
      await tester.pump();

      _expectLine(tester, 'LIVE', Colors.green);
      await _expectNoSnackBarFor(tester);
    });

    testWidgets('AC-216 경계: paused 동안 재시도만 오고 복구가 없으면 복귀 후 Reconnecting', (
      tester,
    ) async {
      await mountTab(tester);
      await tapStart(tester);

      await _setLifecycle(AppLifecycleState.paused);
      for (var attempt = 1; attempt <= 3; attempt++) {
        wsClient.onReconnectAttempt!(attempt);
      }
      await tester.pump();

      await _setLifecycle(AppLifecycleState.resumed);
      await tester.pump();

      _expectLine(tester, 'RECONNECTING', Colors.amber);
      await _expectNoSnackBarFor(tester, seconds: 10);
    });

    testWidgets('AC-217 Stop 후 회색 Not connected, 다시 Start 하면 이전 Live 가 남지 않는다', (
      tester,
    ) async {
      await mountTab(tester);
      await tapStart(tester);
      _expectLine(tester, 'LIVE', Colors.green);

      await tapStop(tester);
      _expectLine(tester, 'NOT CONNECTED', Colors.grey, reason: 'Stop 뒤');

      wsClient.connectGate = Completer<void>();
      await tapStart(tester);
      _expectLine(
        tester,
        'NOT CONNECTED',
        Colors.grey,
        reason: '두 번째 세션의 첫 연결 완료 전',
      );

      wsClient.connectGate!.complete();
      await tester.pumpAndSettle();
      _expectLine(tester, 'LIVE', Colors.green);
    });

    testWidgets('AC-217 경계: 이전 세션이 Reconnecting 중에 Stop 돼도 다음 세션은 첫 연결 뒤 Live', (
      tester,
    ) async {
      await mountTab(tester);
      await tapStart(tester);
      wsClient.onReconnectAttempt!(4);
      await tester.pump();
      _expectLine(tester, 'RECONNECTING', Colors.amber);

      await tapStop(tester);
      _expectLine(tester, 'NOT CONNECTED', Colors.grey, reason: 'Stop 뒤');
      await tapStart(tester);

      _expectLine(tester, 'LIVE', Colors.green);
    });

    testWidgets('AC-218 첫 연결 중에 재시도가 먼저 오면 완료 뒤에도 Reconnecting', (tester) async {
      await mountTab(tester);
      wsClient.connectGate = Completer<void>();
      await tapStart(tester);

      wsClient.onReconnectAttempt!(1);
      await tester.pump();
      wsClient.connectGate!.complete();
      await tester.pumpAndSettle();

      _expectLine(tester, 'RECONNECTING', Colors.amber);

      wsClient.onReconnected!();
      await tester.pump();
      _expectLine(tester, 'LIVE', Colors.green);
    });

    testWidgets('AC-219 줄은 Target Language 위, 오른쪽 끝에 있다', (tester) async {
      await mountTab(tester);
      await tapStart(tester);

      final line = tester.getRect(find.byKey(LinkStatusLine.lineKey));
      final target = tester.getRect(find.text('Target Language'));
      final stop = tester.getRect(find.widgetWithText(ElevatedButton, 'Stop'));

      expect(line.bottom, lessThanOrEqualTo(target.top));
      expect(line.right, closeTo(stop.right, 1));
      expect(tester.takeException(), isNull);
    });

    testWidgets('AC-220 park → Connection error, 재개 → Reconnecting, 복구 → Live, 토스트 0개', (
      tester,
    ) async {
      await mountTab(tester);
      await tapStart(tester);
      expect(wsClient.onParked, isNotNull, reason: '탭이 onParked 를 넘겨야 한다');

      wsClient.onParked!();
      await tester.pump();
      _expectLine(tester, 'CONNECTION ERROR', Colors.red);
      expect(find.byType(SnackBar), findsNothing);

      wsClient.onReconnectAttempt!(1);
      await tester.pump();
      _expectLine(tester, 'RECONNECTING', Colors.amber);
      expect(find.byType(SnackBar), findsNothing);

      wsClient.onReconnected!();
      await tester.pump();
      _expectLine(tester, 'LIVE', Colors.green);
      await _expectNoSnackBarFor(tester, seconds: 10);
    });

    testWidgets('AC-220 경계: inactive 중 park 되면 Connection error 가 그려진다', (tester) async {
      // Design §1.6: inactive keeps frames on, so this is the one window
      // where the parked label actually reaches the screen.
      listenPlatform.startResult = false;
      await mountTab(tester);
      await tapStart(tester);

      await _setLifecycle(AppLifecycleState.inactive);
      wsClient.onParked!();
      await tester.pump();
      _expectLine(tester, 'CONNECTION ERROR', Colors.red);

      await _setLifecycle(AppLifecycleState.resumed);
      wsClient.onReconnectAttempt!(1);
      await tester.pump();
      _expectLine(tester, 'RECONNECTING', Colors.amber);
    });

    testWidgets('AC-306 Start 전 회색 Not connected 한 줄이 Target Language 위·오른쪽 끝에 있다', (
      tester,
    ) async {
      final container = await mountTab(tester);
      expect(
        container.read(rtmpScreenFlowProvider).value?.status,
        ScreenState.waiting,
      );
      _expectLine(tester, 'NOT CONNECTED', Colors.grey);

      final line = tester.getRect(find.byKey(LinkStatusLine.lineKey));
      final dot = tester.getRect(find.byKey(LinkStatusLine.dotKey));
      final target = tester.getRect(find.text('Target Language'));
      final start = tester.getRect(find.widgetWithText(ElevatedButton, 'Start'));
      expect(line.bottom, lessThanOrEqualTo(target.top));
      expect(dot.bottom, lessThanOrEqualTo(target.top));
      expect(line.right, closeTo(start.right, 1));
      expect(dot.right, lessThanOrEqualTo(line.left));
      expect(tester.takeException(), isNull);
    });

    testWidgets('AC-307 세션 흐름 Not connected → Live → Reconnecting → Connection error → Stop 후 Not connected', (
      tester,
    ) async {
      await mountTab(tester);
      _expectLine(tester, 'NOT CONNECTED', Colors.grey, reason: 'Start 전');

      wsClient.connectGate = Completer<void>();
      await tapStart(tester);
      _expectLine(tester, 'NOT CONNECTED', Colors.grey, reason: '첫 연결 중');

      wsClient.connectGate!.complete();
      await tester.pumpAndSettle();
      _expectLine(tester, 'LIVE', Colors.green, reason: '첫 연결 완료');

      wsClient.onReconnectAttempt!(1);
      await tester.pump();
      _expectLine(tester, 'RECONNECTING', Colors.amber, reason: '재시도');

      wsClient.onParked!();
      await tester.pump();
      _expectLine(tester, 'CONNECTION ERROR', Colors.red, reason: 'park');

      await tapStop(tester);
      _expectLine(tester, 'NOT CONNECTED', Colors.grey, reason: 'Stop 뒤');
      expect(find.widgetWithText(ElevatedButton, 'Start'), findsOneWidget);
    });

    testWidgets('AC-307 경계: Live 에서 Stop 해도 대기 화면에 Live·초록이 남지 않는다', (
      tester,
    ) async {
      await mountTab(tester);
      await tapStart(tester);
      _expectLine(tester, 'LIVE', Colors.green);

      await tapStop(tester);
      _expectLine(tester, 'NOT CONNECTED', Colors.grey);
      expect(find.text('LIVE'), findsNothing);

      // A late callback from the stopped session must not repaint the waiting
      // screen either.
      wsClient.onReconnected!();
      await tester.pump();
      _expectLine(tester, 'NOT CONNECTED', Colors.grey, reason: 'Stop 뒤 늦은 콜백');
    });

    testWidgets('AC-220 경계: 탭을 떠난 뒤 상태 콜백이 와도 예외가 없다', (tester) async {
      await mountTab(tester);
      await tapStart(tester);
      final onAttempt = wsClient.onReconnectAttempt!;
      final onReconnected = wsClient.onReconnected!;
      final onParked = wsClient.onParked!;

      await swipeAway(tester);
      onParked();
      onAttempt(1);
      onReconnected();
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.byType(SnackBar), findsNothing);
    });
  });
}
