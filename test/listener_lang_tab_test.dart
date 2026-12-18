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
import 'package:mvp/provider/node_ws_client_provider.dart';
import 'package:mvp/provider/rest_client_provider.dart';
import 'package:mvp/provider/screen_awake_provider.dart';
import 'package:mvp/provider/ws_client_provider.dart';
import 'package:mvp/rest_client.dart';
import 'package:mvp/rtmp_translation_tab.dart';
import 'package:mvp/screen_awake.dart';
import 'package:mvp/type.dart';
import 'package:mvp/ws_client.dart';

/// Records the targetLang of every start and hands out 'rtmp-1'.
class _FakeRestClient extends RestClient {
  _FakeRestClient(super.config);

  final List<String> targetLangs = <String>[];
  final List<String> stoppedSessions = <String>[];

  /// While set and not completed, the start POST is still in flight.
  Completer<void>? startGate;

  @override
  Future<void> startSession(
    StateController<AsyncValue<StartSessionResponse?>> resultController, {
    required String sourceLang,
    required String targetLang,
  }) async {
    targetLangs.add(targetLang);
    final gate = startGate;
    if (gate != null) {
      await gate.future;
    }
    resultController.state = AsyncValue.data(
      StartSessionResponse(
        sessionId: 'rtmp-1',
        webSocketUrl: 'ws://127.0.0.1:1/ws?sessionId=rtmp-1',
      ),
    );
  }

  @override
  Future<void> stopSession(String sessionId) async {
    stoppedSessions.add(sessionId);
  }
}

/// Records the targetLang of every start and hands out 'mic-1'.
class _FakeMicClient extends MicClient {
  _FakeMicClient(super.config);

  final List<String> targetLangs = <String>[];
  final List<String> stoppedSessions = <String>[];

  /// While set and not completed, the start POST is still in flight.
  Completer<void>? startGate;

  @override
  Future<void> startMic(
    StateController<AsyncValue<StartSessionResponse?>> resultController, {
    required String sourceLang,
    required String targetLang,
  }) async {
    targetLangs.add(targetLang);
    final gate = startGate;
    if (gate != null) {
      await gate.future;
    }
    resultController.state = AsyncValue.data(
      StartSessionResponse(
        sessionId: 'mic-1',
        webSocketUrl: 'ws://127.0.0.1:1/ws?sessionId=mic-1',
      ),
    );
  }

  @override
  Future<void> stopSession(String sessionId) async {
    stoppedSessions.add(sessionId);
  }
}

/// Downlink stand-in that records the URL each connectWithRetry was handed.
class _RecordingWsClient extends WsClient {
  _RecordingWsClient() : super(clientId: () => null);

  final List<String> webSocketUrls = <String>[];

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
  }) async {
    webSocketUrls.add(webSocketUrl);
  }

  @override
  void setForeground(bool foreground) {}

  @override
  void stopReconnecting() {}

  @override
  Future<void> close() async {}
}

/// Uplink stand-in: records the sessionIds it was asked to connect with.
class _FakeNodeWs extends NodeWsClient {
  _FakeNodeWs() : super('http://127.0.0.1:1', null);

  final List<String> sessionIds = <String>[];

  @override
  Future<void> connect({
    required String sessionId,
    void Function(Object reason)? onSessionLost,
  }) async {
    sessionIds.add(sessionId);
  }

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

class _GrantedMicPermission implements MicPermissionPlatform {
  /// While set and not completed, the permission request is still pending.
  Completer<void>? gate;

  @override
  Future<Object?> requestMicPermission() async {
    final pending = gate;
    if (pending != null) {
      await pending.future;
    }
    return const {'granted': true};
  }

  @override
  Future<void> openAppSettings() async {}
}

class _FakeAudioCapture extends AudioCaptureService {
  _FakeAudioCapture() : super(FlutterAudioCapture());

  @override
  Future<void> initAudioCapture() async {}

  @override
  Future<void> startCapture(void Function(Uint8List data) onAudioFrame) async {}

  @override
  Future<void> stopCapture() async {}
}

class _FakeMicTts extends MicServerTtsService {
  _FakeMicTts(super.config, {required super.player});

  @override
  Future<void> stop() async {}
}

class _NullScreenPlatform implements ScreenAwakePlatform {
  @override
  Future<void> setKeepScreenOn(bool on) async {}
}

class _FakeListenPlatform implements ListenServicePlatform {
  @override
  Future<bool> start(ListenServiceType type) async => true;

  @override
  Future<void> stop() async {}

  @override
  Future<NotificationPermissionStatus> notificationPermissionStatus() async =>
      NotificationPermissionStatus.granted;
}

void main() {
  late _FakeRestClient restClient;
  late _FakeMicClient micClient;
  late _GrantedMicPermission micPermission;
  late _FakeNodeWs nodeWs;
  late _RecordingWsClient wsClient;
  late ScreenAwakeController screenAwake;
  late ListenServiceController listenService;

  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    dotenv.loadFromString(envString: 'HOST=http://127.0.0.1:1');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      const MethodChannel('flutter_tts'),
      (call) async => null,
    );
    // MicServerTtsService builds a real AudioPlayer, whose constructor talks to
    // these channels. Unmocked, the error lands after the body ends.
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
    restClient = _FakeRestClient(config);
    micClient = _FakeMicClient(config);
    micPermission = _GrantedMicPermission();
    nodeWs = _FakeNodeWs();
    wsClient = _RecordingWsClient();
    screenAwake = ScreenAwakeController(_NullScreenPlatform());
    listenService = ListenServiceController(_FakeListenPlatform());
  });

  // Inline: `Override` is not exported from the flutter_riverpod barrel.
  Widget hostFor(Widget child) => ProviderScope(
    overrides: [
      restClientProvider.overrideWithValue(restClient),
      rtmpWsClientProvider.overrideWithValue(wsClient),
      micPermissionProvider.overrideWithValue(
        MicPermissionGate(micPermission),
      ),
      micClientProvider.overrideWithValue(micClient),
      nodeWsClientProvider.overrideWithValue(nodeWs),
      micWsClientProvider.overrideWithValue(wsClient),
      screenAwakeProvider.overrideWithValue(screenAwake),
      listenServiceProvider.overrideWithValue(listenService),
    ],
    child: MaterialApp(home: Scaffold(body: child)),
  );

  void setSurface(WidgetTester tester) {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  Future<void> mountRtmp(WidgetTester tester) async {
    setSurface(tester);
    await tester.pumpWidget(
      hostFor(RtmpTranslationTab(service: MicServerTtsService(ApiConfig.local()))),
    );
  }

  Future<void> mountMic(WidgetTester tester) async {
    setSurface(tester);
    await tester.pumpWidget(
      hostFor(
        MicTranslationTab(
          audioCapture: _FakeAudioCapture(),
          micTtsService: _FakeMicTts(ApiConfig.local(), player: null),
        ),
      ),
    );
  }

  /// The target-language dropdown's current value (the second dropdown; the
  /// first is the source language).
  String? targetDropdownValue(WidgetTester tester) => tester
      .state<FormFieldState<String>>(
        find.byType(DropdownButtonFormField<String>).last,
      )
      .value;

  Future<void> pickSwahili(WidgetTester tester) async {
    await tester.tap(find.text('English'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Swahili').last);
    await tester.pumpAndSettle();
    expect(targetDropdownValue(tester), 'SW');
  }

  /// Same as [pickSwahili], but without pumpAndSettle: while the start POST is
  /// held the Start button shows a spinner that never settles.
  Future<void> pickSwahiliWhileStarting(WidgetTester tester) async {
    await tester.tap(find.text('English'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.tap(find.text('Swahili').last);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(targetDropdownValue(tester), 'SW', reason: '시작 중 드롭다운이 실제로 바뀌어야 한다');
  }

  Future<void> tapStart(WidgetTester tester) async {
    await tester.tap(find.widgetWithText(ElevatedButton, 'Start'));
    await tester.pumpAndSettle();
  }

  Future<void> tapStop(WidgetTester tester) async {
    await tester.tap(find.widgetWithText(ElevatedButton, 'Stop'));
    await tester.pumpAndSettle();
  }

  /// Unmounts the tab so its dispose runs inside the test body.
  Future<void> unmount(WidgetTester tester) async {
    await tester.pumpWidget(hostFor(const SizedBox.shrink()));
    await tester.pumpAndSettle();
  }

  Uri downlink(int index) => Uri.parse(wsClient.webSocketUrls[index]);

  group('URL 탭', () {
    // AC-407
    testWidgets('AC-407 기본(English)으로 Start 하면 다운링크 lang=en-US, 시작 요청도 en-US', (
      tester,
    ) async {
      await mountRtmp(tester);
      await tapStart(tester);

      expect(restClient.targetLangs, ['en-US']);
      expect(wsClient.webSocketUrls, hasLength(1));
      final uri = downlink(0);
      expect(uri.queryParameters['lang'], 'en-US');
      expect(uri.queryParameters['sessionId'], 'rtmp-1');
      expect(uri.queryParameters, {'sessionId': 'rtmp-1', 'lang': 'en-US'});
      expect(uri.host, '127.0.0.1');
      expect(uri.port, 1);
      expect(uri.path, '/ws');

      await unmount(tester);
      expect(tester.takeException(), isNull);
    });

    // AC-408
    testWidgets('AC-408 Swahili 로 Start 하면 다운링크 lang=SW, 시작 요청 targetLang 과 같다', (
      tester,
    ) async {
      await mountRtmp(tester);
      await pickSwahili(tester);
      await tapStart(tester);

      expect(restClient.targetLangs, ['SW']);
      expect(wsClient.webSocketUrls, hasLength(1));
      expect(downlink(0).queryParameters, {'sessionId': 'rtmp-1', 'lang': 'SW'});
      expect(downlink(0).queryParameters['lang'], restClient.targetLangs.single);

      await unmount(tester);
      expect(tester.takeException(), isNull);
    });

    // AC-408 경계: 세션마다 그 세션을 시작할 때 고른 언어가 실린다.
    testWidgets('AC-408 경계 English 세션 Stop 뒤 Swahili 로 다시 Start 하면 두 번째만 SW', (
      tester,
    ) async {
      await mountRtmp(tester);
      await tapStart(tester);
      await tapStop(tester);
      await pickSwahili(tester);
      await tapStart(tester);

      expect(restClient.targetLangs, ['en-US', 'SW']);
      expect(wsClient.webSocketUrls, hasLength(2));
      expect(downlink(0).queryParameters['lang'], 'en-US');
      expect(downlink(1).queryParameters['lang'], 'SW');

      await unmount(tester);
      expect(tester.takeException(), isNull);
    });

    // AC-411
    testWidgets('AC-411 URL 탭 시작 POST 중 드롭다운을 Swahili 로 바꿔도 이 세션은 en-US', (
      tester,
    ) async {
      restClient.startGate = Completer<void>();
      await mountRtmp(tester);

      await tester.tap(find.widgetWithText(ElevatedButton, 'Start'));
      await tester.pump();
      expect(restClient.targetLangs, ['en-US'], reason: 'POST 는 English 로 나갔다');
      expect(wsClient.webSocketUrls, isEmpty, reason: 'POST 대기 중');

      await pickSwahiliWhileStarting(tester);

      restClient.startGate!.complete();
      await tester.pumpAndSettle();

      expect(restClient.targetLangs, ['en-US']);
      expect(wsClient.webSocketUrls, hasLength(1));
      expect(downlink(0).queryParameters['lang'], 'en-US');

      await unmount(tester);
      expect(tester.takeException(), isNull);
    });
  });

  group('MIC 탭', () {
    // AC-409
    testWidgets('AC-409 기본(English)으로 Start 하면 다운링크 lang=en-US, 시작 요청도 en-US', (
      tester,
    ) async {
      await mountMic(tester);
      await tapStart(tester);

      expect(micClient.targetLangs, ['en-US']);
      expect(wsClient.webSocketUrls, hasLength(1));
      final uri = downlink(0);
      expect(uri.queryParameters['lang'], 'en-US');
      expect(uri.queryParameters['sessionId'], 'mic-1');
      expect(uri.queryParameters, {'sessionId': 'mic-1', 'lang': 'en-US'});
      expect(uri.path, '/ws');
      // The uplink is handed only the sessionId (FR-4).
      expect(nodeWs.sessionIds, ['mic-1']);

      await unmount(tester);
      expect(tester.takeException(), isNull);
    });

    // AC-410
    testWidgets('AC-410 Swahili 로 Start 하면 다운링크 lang=SW, 시작 요청 targetLang 과 같다', (
      tester,
    ) async {
      await mountMic(tester);
      await pickSwahili(tester);
      await tapStart(tester);

      expect(micClient.targetLangs, ['SW']);
      expect(wsClient.webSocketUrls, hasLength(1));
      expect(downlink(0).queryParameters, {'sessionId': 'mic-1', 'lang': 'SW'});
      expect(downlink(0).queryParameters['lang'], micClient.targetLangs.single);

      await unmount(tester);
      expect(tester.takeException(), isNull);
    });

    // AC-410 경계: 세션마다 그 세션을 시작할 때 고른 언어가 실린다.
    testWidgets('AC-410 경계 English 세션 Stop 뒤 Swahili 로 다시 Start 하면 두 번째만 SW', (
      tester,
    ) async {
      await mountMic(tester);
      await tapStart(tester);
      await tapStop(tester);
      await pickSwahili(tester);
      await tapStart(tester);

      expect(micClient.targetLangs, ['en-US', 'SW']);
      expect(wsClient.webSocketUrls, hasLength(2));
      expect(downlink(0).queryParameters['lang'], 'en-US');
      expect(downlink(1).queryParameters['lang'], 'SW');

      await unmount(tester);
      expect(tester.takeException(), isNull);
    });

    // AC-411
    testWidgets('AC-411 MIC 탭 시작 POST 중 드롭다운을 Swahili 로 바꿔도 이 세션은 en-US', (
      tester,
    ) async {
      micClient.startGate = Completer<void>();
      await mountMic(tester);

      await tester.tap(find.widgetWithText(ElevatedButton, 'Start'));
      await tester.pump();
      await tester.pump();
      expect(micClient.targetLangs, ['en-US'], reason: 'POST 는 English 로 나갔다');
      expect(wsClient.webSocketUrls, isEmpty, reason: 'POST 대기 중');

      await pickSwahiliWhileStarting(tester);

      micClient.startGate!.complete();
      await tester.pumpAndSettle();

      expect(micClient.targetLangs, ['en-US']);
      expect(wsClient.webSocketUrls, hasLength(1));
      expect(downlink(0).queryParameters['lang'], 'en-US');

      await unmount(tester);
      expect(tester.takeException(), isNull);
    });

    // AC-411 경계: 첫 await 는 POST 가 아니라 권한 확인이다. 그 전에 고정해야 한다.
    testWidgets('AC-411 경계 MIC 탭 권한 확인 중 Swahili 로 바꿔도 이 세션은 en-US', (
      tester,
    ) async {
      micPermission.gate = Completer<void>();
      await mountMic(tester);

      await tester.tap(find.widgetWithText(ElevatedButton, 'Start'));
      await tester.pump();
      expect(micClient.targetLangs, isEmpty, reason: '권한 확인 대기 중');

      await pickSwahiliWhileStarting(tester);

      micPermission.gate!.complete();
      await tester.pumpAndSettle();

      expect(micClient.targetLangs, ['en-US']);
      expect(wsClient.webSocketUrls, hasLength(1));
      expect(downlink(0).queryParameters, {
        'sessionId': 'mic-1',
        'lang': 'en-US',
      });

      await unmount(tester);
      expect(tester.takeException(), isNull);
    });
  });
}
