import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:mvp/api_config.dart';
import 'package:mvp/listen_service.dart';
import 'package:mvp/provider/listen_service_provider.dart';
import 'package:mvp/provider/rest_client_provider.dart';
import 'package:mvp/provider/screen_awake_provider.dart';
import 'package:mvp/provider/screen_change_provider.dart';
import 'package:mvp/provider/ws_client_provider.dart';
import 'package:mvp/rest_client.dart';
import 'package:mvp/rtmp_translation_tab.dart';
import 'package:mvp/screen_awake.dart';
import 'package:mvp/tts_service.dart';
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
    this.onReconnectAttempt = onReconnectAttempt;
    this.onReconnected = onReconnected;
    this.onPermanentFailure = onPermanentFailure;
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

void main() {
  late _FakeRestClient restClient;
  late _FakeWsClient wsClient;
  late _RecordingPlatform platform;
  late ScreenAwakeController screenAwake;
  late TextToSpeechService tts;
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
  });

  setUp(() {
    restClient = _FakeRestClient(ApiConfig.local());
    wsClient = _FakeWsClient();
    platform = _RecordingPlatform();
    screenAwake = ScreenAwakeController(platform);
    tts = TextToSpeechService(FlutterTts());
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
    expect(find.text('연결 복구 실패. 다시 시작해 주세요.'), findsOneWidget);
  });

  testWidgets('AC-14 첫 연결 실패에서 화면 유지를 끈다', (tester) async {
    wsClient.throwOnConnect = true;
    await mountTab(tester);

    await tapStart(tester);

    expect(platform.calls, [true, false]);
    expect(screenAwake.isHeld, isFalse);
    expect(find.text('세션 시작에 실패했습니다. 다시 시도해 주세요.'), findsOneWidget);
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
      expect(find.text('세션 시작에 실패했습니다. 다시 시도해 주세요.'), findsOneWidget);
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
}
