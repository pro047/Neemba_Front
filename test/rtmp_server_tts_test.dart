import 'dart:async';
import 'dart:convert';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:mvp/api_config.dart';
import 'package:mvp/listen_service.dart';
import 'package:mvp/mic_server_tts_service.dart';
import 'package:mvp/mode_select_screen.dart';
import 'package:mvp/provider/listen_service_provider.dart';
import 'package:mvp/provider/mic_server_tts_provider.dart';
import 'package:mvp/provider/rest_client_provider.dart';
import 'package:mvp/provider/rtmp_server_tts_provider.dart';
import 'package:mvp/provider/screen_awake_provider.dart';
import 'package:mvp/provider/ws_client_provider.dart';
import 'package:mvp/rest_client.dart';
import 'package:mvp/rtmp_translation_tab.dart';
import 'package:mvp/screen_awake.dart';
import 'package:mvp/subtitle_list_view.dart';
import 'package:mvp/type.dart';
import 'package:mvp/ws_client.dart';

const String _swahiliFallbackNotice = "Swahili voice isn't available. Playing in English instead.";

/// Stands in for AudioPlayer without touching its constructor, which would
/// reach the platform channels and wait on a `prepared` event no mock sends.
/// Playback "ends" only when the test adds to [complete].
class _FakePlayer extends Fake implements AudioPlayer {
  final StreamController<void> complete = StreamController<void>.broadcast();
  final List<String> calls = <String>[];

  @override
  Stream<void> get onPlayerComplete => complete.stream;

  @override
  Future<void> play(
    Source source, {
    double? volume,
    double? balance,
    AudioContext? ctx,
    Duration? position,
    PlayerMode? mode,
  }) async {
    calls.add('play');
  }

  @override
  Future<void> stop() async {
    calls.add('stop');
  }

  @override
  Future<void> dispose() async {
    calls.add('dispose');
  }
}

class _Reply {
  const _Reply(this.status, this.body);

  final int status;
  final Map<String, Object?> body;
}

_Reply _ok({bool usedFallback = false}) => _Reply(200, {
  // Any decodable base64; the fake player never decodes it.
  'audioContent': base64Encode(const [1, 2, 3]),
  'usedFallback': usedFallback,
});

/// The `/api/mic/tts` endpoint: records every request, answers from [script]
/// in order (200 once the script runs out), and while [hold] is set keeps
/// each answer back until [releaseAll].
class _TtsServer extends http.BaseClient {
  final List<http.Request> requests = <http.Request>[];
  final List<_Reply> script = <_Reply>[];
  bool hold = false;
  final List<Completer<void>> _held = <Completer<void>>[];

  void releaseAll() {
    final held = List<Completer<void>>.of(_held);
    _held.clear();
    for (final gate in held) {
      if (!gate.isCompleted) gate.complete();
    }
  }

  Map<String, dynamic> bodyOf(int i) =>
      jsonDecode(requests[i].body) as Map<String, dynamic>;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    requests.add(request as http.Request);
    final reply = script.isEmpty ? _ok() : script.removeAt(0);
    if (hold) {
      final gate = Completer<void>();
      _held.add(gate);
      await gate.future;
    }
    return http.StreamedResponse(
      Stream.value(utf8.encode(jsonEncode(reply.body))),
      reply.status,
      headers: {'content-type': 'application/json'},
    );
  }
}

/// Records what the tab asks of the service instead of synthesizing. The
/// index notifier is the real one inherited from the service.
class _RecordingTts extends MicServerTtsService {
  _RecordingTts()
    : super(ApiConfig.local(), httpClient: _TtsServer(), player: _FakePlayer());

  final List<(String, String)> enqueued = <(String, String)>[];
  final List<(int, String, String)> spoken = <(int, String, String)>[];
  int stopCalls = 0;
  bool speakResult = false;

  int get touches => enqueued.length + spoken.length + stopCalls;

  @override
  Future<void> enqueue(
    String sentence, {
    required String language,
    String fallbackLanguage = 'en-US',
  }) async {
    enqueued.add((sentence, language));
  }

  @override
  Future<bool> speakAt(
    int index,
    String text, {
    required String language,
    String fallbackLanguage = 'en-US',
  }) async {
    spoken.add((index, text, language));
    return speakResult;
  }

  @override
  Future<void> stop() async {
    stopCalls++;
  }
}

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

/// Keeps the onText callback the tab hands to the socket so a test can feed
/// subtitles in.
class _FakeWsClient extends WsClient {
  _FakeWsClient() : super(clientId: () => null);

  void Function(String)? onText;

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
    this.onText = onText;
  }

  @override
  void setForeground(bool foreground) {}

  @override
  void stopReconnecting() {}

  @override
  Future<void> close() async {}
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
  // Every call that reaches the device TTS plugin. Must stay empty.
  final ttsChannelCalls = <String>[];

  late _FakeRestClient restClient;
  late _FakeWsClient wsClient;
  late ScreenAwakeController screenAwake;
  late ListenServiceController listenService;

  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    dotenv.loadFromString(envString: 'HOST=http://127.0.0.1:1');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(const MethodChannel('flutter_tts'), (
      call,
    ) async {
      ttsChannelCalls.add(call.method);
      return null;
    });
    // Only ModeSelectScreen (real providers) builds a real AudioPlayer; its
    // constructor talks to these channels.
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
    ttsChannelCalls.clear();
    restClient = _FakeRestClient(ApiConfig.local());
    wsClient = _FakeWsClient();
    screenAwake = ScreenAwakeController(_NullScreenPlatform());
    listenService = ListenServiceController(_FakeListenPlatform());
  });

  Widget hostFor(Widget child) => ProviderScope(
    overrides: [
      restClientProvider.overrideWithValue(restClient),
      rtmpWsClientProvider.overrideWithValue(wsClient),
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

  /// Zero-time pumps: lets microtasks run and draws the frame they schedule,
  /// without advancing any timer.
  Future<void> settle(WidgetTester tester) async {
    await tester.pump();
    await tester.pump();
  }

  Future<void> mountTab(WidgetTester tester, MicServerTtsService service) async {
    setSurface(tester);
    await tester.pumpWidget(hostFor(RtmpTranslationTab(service: service)));
  }

  Future<void> pickSwahili(WidgetTester tester) async {
    await tester.tap(find.text('English'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Swahili').last);
    await tester.pumpAndSettle();
  }

  Future<void> start(WidgetTester tester) async {
    await tester.tap(find.widgetWithText(ElevatedButton, 'Start'));
    await tester.pumpAndSettle();
    expect(wsClient.onText, isNotNull, reason: '세션이 시작돼야 자막을 넣을 수 있다');
  }

  Future<void> deliver(WidgetTester tester, String text) async {
    wsClient.onText!(text);
    await settle(tester);
  }

  SubtitleListView listView(WidgetTester tester) =>
      tester.widget<SubtitleListView>(find.byType(SubtitleListView));

  /// Puts one subtitle line on screen through a real service and lets its
  /// auto-read finish, then forgets that traffic so the test counts only what
  /// it does next.
  Future<void> primeOneLine(
    WidgetTester tester,
    _TtsServer server,
    _FakePlayer player,
    String text,
  ) async {
    await deliver(tester, text);
    expect(server.requests, hasLength(1), reason: '자동 읽기 요청');
    expect(player.calls, contains('play'));
    player.complete.add(null);
    await settle(tester);
    server.requests.clear();
    player.calls.clear();
  }

  group('AC-1 자동 읽기 언어', () {
    testWidgets('AC-1 Swahili 에서 새 자막은 sw-KE 로 한 번 enqueue 된다', (tester) async {
      final tts = _RecordingTts();
      await mountTab(tester, tts);
      await pickSwahili(tester);
      await start(tester);

      await deliver(tester, 'Habari');

      expect(tts.enqueued, [('Habari', 'sw-KE')]);
      expect(tester.takeException(), isNull);
    });

    testWidgets('AC-1 기본 English 에서 새 자막은 en-US 로 enqueue 된다', (tester) async {
      final tts = _RecordingTts();
      await mountTab(tester, tts);
      await start(tester);

      await deliver(tester, 'Hello');

      expect(tts.enqueued, [('Hello', 'en-US')]);
    });
  });

  testWidgets('AC-2 자동 읽기는 서버 /api/mic/tts 로 가고 기기 TTS 는 안 쓴다', (
    tester,
  ) async {
    final server = _TtsServer();
    final player = _FakePlayer();
    final service = MicServerTtsService(
      ApiConfig.local(),
      httpClient: server,
      player: player,
    );
    await mountTab(tester, service);
    await pickSwahili(tester);
    await start(tester);

    await deliver(tester, 'Habari');

    expect(server.requests, hasLength(1));
    expect(server.requests.single.method, 'POST');
    expect(server.requests.single.url.path, '/api/mic/tts');
    final body = server.bodyOf(0);
    expect(body['text'], 'Habari');
    expect(body['language'], 'sw-KE');
    expect(body['fallbackLanguage'], 'en-US');
    expect(player.calls, contains('play'));

    player.complete.add(null);
    await settle(tester);
    expect(ttsChannelCalls, isEmpty);
    expect(tester.takeException(), isNull);
  });

  group('AC-3 줄 탭 아이콘', () {
    testWidgets('AC-3 탭하면 합성 대기 중에 정지 아이콘, 같은 줄 재탭이면 정지', (tester) async {
      final server = _TtsServer();
      final player = _FakePlayer();
      final service = MicServerTtsService(
        ApiConfig.local(),
        httpClient: server,
        player: player,
      );
      await mountTab(tester, service);
      await start(tester);
      await primeOneLine(tester, server, player, 'a');

      server.hold = true;
      await tester.tap(find.text('‣ a'));
      await settle(tester);

      expect(server.requests, hasLength(1));
      expect(server.bodyOf(0)['language'], 'en-US');
      expect(service.currentSpeakingIndex, 0);
      expect(listView(tester).speakingIndex, 0);
      expect(find.byIcon(Icons.stop), findsOneWidget);

      await tester.tap(find.text('‣ a'));
      await settle(tester);

      expect(service.currentSpeakingIndex, isNull);
      expect(listView(tester).speakingIndex, isNull);
      expect(find.byIcon(Icons.stop), findsNothing);
      expect(server.requests, hasLength(1), reason: '재탭은 정지이지 새 합성이 아니다');

      server.releaseAll();
      await settle(tester);
      expect(listView(tester).speakingIndex, isNull);
      expect(player.calls, isNot(contains('play')), reason: '정지된 줄의 늦은 응답은 재생하지 않는다');
      expect(tester.takeException(), isNull);
    });

    testWidgets('AC-3 재생 중에는 정지 아이콘, 재생이 끝나면 재생 아이콘으로 돌아온다', (
      tester,
    ) async {
      final server = _TtsServer();
      final player = _FakePlayer();
      final service = MicServerTtsService(
        ApiConfig.local(),
        httpClient: server,
        player: player,
      );
      await mountTab(tester, service);
      await start(tester);
      await primeOneLine(tester, server, player, 'a');

      server.hold = true;
      await tester.tap(find.text('‣ a'));
      await settle(tester);
      server.releaseAll();
      await settle(tester);

      expect(player.calls, contains('play'));
      expect(service.currentSpeakingIndex, 0);
      expect(listView(tester).speakingIndex, 0);
      expect(find.byIcon(Icons.stop), findsOneWidget);

      player.complete.add(null);
      await settle(tester);

      expect(service.currentSpeakingIndex, isNull);
      expect(listView(tester).speakingIndex, isNull);
      expect(find.byIcon(Icons.stop), findsNothing);
      expect(find.byIcon(Icons.play_arrow), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    // Boundary: moving to another line while the first is still synthesizing.
    // The first line's late answer must not clear the second line's icon.
    testWidgets('AC-3 경계 다른 줄로 옮기면 아이콘도 옮겨가고 이전 줄 늦은 응답이 지우지 않는다', (
      tester,
    ) async {
      final server = _TtsServer();
      final player = _FakePlayer();
      final service = MicServerTtsService(
        ApiConfig.local(),
        httpClient: server,
        player: player,
      );
      await mountTab(tester, service);
      await start(tester);
      await primeOneLine(tester, server, player, 'a');
      server.hold = false;
      await deliver(tester, 'b');
      player.complete.add(null);
      await settle(tester);
      server.requests.clear();
      player.calls.clear();

      server.hold = true;
      await tester.tap(find.text('‣ a'));
      await settle(tester);
      expect(listView(tester).speakingIndex, 0);

      await tester.tap(find.text('‣ b'));
      await settle(tester);
      expect(service.currentSpeakingIndex, 1);
      expect(listView(tester).speakingIndex, 1);
      expect(find.byIcon(Icons.stop), findsOneWidget);
      expect(server.requests, hasLength(2));
      expect(server.bodyOf(1)['text'], 'b');

      server.releaseAll();
      await settle(tester);
      expect(service.currentSpeakingIndex, 1);
      expect(listView(tester).speakingIndex, 1);
      expect(player.calls.where((c) => c == 'play'), hasLength(1));

      player.complete.add(null);
      await settle(tester);
      expect(listView(tester).speakingIndex, isNull);
      expect(find.byIcon(Icons.play_arrow), findsNWidgets(2));
      expect(tester.takeException(), isNull);
    });
  });

  group('AC-4 Clear Text', () {
    testWidgets('AC-4 Clear Text 는 서비스 stop() 을 한 번 부르고 자막을 비운다', (tester) async {
      final tts = _RecordingTts();
      await mountTab(tester, tts);
      await start(tester);
      await deliver(tester, 'a');
      await deliver(tester, 'b');
      expect(listView(tester).texts, hasLength(2));
      expect(tts.stopCalls, 0);

      await tester.tap(find.widgetWithText(ElevatedButton, 'Clear Text'));
      await settle(tester);

      expect(tts.stopCalls, 1);
      expect(listView(tester).texts, isEmpty);
      expect(tester.takeException(), isNull);
    });
  });

  group('Stop 정지', () {
    // Regression: Stop used to leave the queue alone, so lines enqueued before
    // Stop kept being read aloud for ~36 s on a real device (2026-12-19).
    testWidgets('Stop 은 서비스 stop() 을 한 번 불러 대기 중인 읽기를 멈춘다', (tester) async {
      final tts = _RecordingTts();
      await mountTab(tester, tts);
      await start(tester);
      await deliver(tester, 'a');
      await deliver(tester, 'b');
      expect(tts.stopCalls, 0);

      await tester.tap(find.widgetWithText(ElevatedButton, 'Stop'));
      await tester.pumpAndSettle();

      expect(tts.stopCalls, 1);
      expect(restClient.stoppedSessions, ['rtmp-1']);
      expect(tester.takeException(), isNull);
    });
  });

  group('AC-5 dispose 정지', () {
    testWidgets('AC-5 세션 없이 탭을 떠나도 stop() 이 한 번 불린다', (tester) async {
      final tts = _RecordingTts();
      await mountTab(tester, tts);
      expect(tts.stopCalls, 0);

      await tester.pumpWidget(hostFor(const SizedBox.shrink()));
      await tester.pumpAndSettle();

      expect(tts.stopCalls, 1);
      expect(tester.takeException(), isNull);
    });

    testWidgets('AC-5 세션 중 탭을 떠나도 stop() 이 한 번 불린다', (tester) async {
      final tts = _RecordingTts();
      await mountTab(tester, tts);
      await start(tester);
      await deliver(tester, 'a');
      expect(tts.stopCalls, 0);

      await tester.pumpWidget(hostFor(const SizedBox.shrink()));
      await tester.pumpAndSettle();

      expect(tts.stopCalls, 1);
      expect(restClient.stoppedSessions, ['rtmp-1']);
      expect(tester.takeException(), isNull);
    });

    testWidgets('AC-5 줄 탭 합성 대기 중 탭을 떠나도 늦은 응답·알림이 예외를 내지 않는다', (
      tester,
    ) async {
      final server = _TtsServer()..hold = true;
      final player = _FakePlayer();
      final service = MicServerTtsService(
        ApiConfig.local(),
        httpClient: server,
        player: player,
      );
      await mountTab(tester, service);
      await start(tester);
      await deliver(tester, 'a'); // auto-read request, held
      await tester.tap(find.text('‣ a')); // tap request, held
      await settle(tester);
      expect(service.currentSpeakingIndex, 0);

      await tester.pumpWidget(hostFor(const SizedBox.shrink()));
      await settle(tester);
      expect(service.currentSpeakingIndex, isNull, reason: 'dispose 가 stop() 을 불렀다');

      server.releaseAll();
      await settle(tester);
      expect(player.calls, isNot(contains('play')));
      expect(tester.takeException(), isNull);

      // A notification after dispose: the State is gone, so nothing may
      // reach setState.
      unawaited(service.speakAt(1, 'late', language: 'en-US'));
      await settle(tester);
      expect(service.currentSpeakingIndex, 1);
      expect(tester.takeException(), isNull);

      await service.stop();
      server.releaseAll();
      await settle(tester);
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('AC-6 앱 화면에서 URL 탭은 전용 서버 TTS 를 받고 기기 TTS 를 안 쓴다', (
    tester,
  ) async {
    setSurface(tester);
    await tester.pumpWidget(
      const ProviderScope(child: MaterialApp(home: ModeSelectScreen())),
    );
    final container = ProviderScope.containerOf(
      tester.element(find.byType(ModeSelectScreen)),
    );

    final injected = tester
        .widget<RtmpTranslationTab>(find.byType(RtmpTranslationTab))
        .service;
    expect(identical(injected, container.read(rtmpServerTtsProvider)), isTrue);
    expect(
      identical(injected, container.read(micServerTtsProvider)),
      isFalse,
      reason: 'URL 과 MIC 는 서로 다른 인스턴스여야 한쪽 stop() 이 다른 쪽을 끊지 않는다',
    );

    await tester.tap(find.text('MIC'));
    await tester.pumpAndSettle();

    expect(ttsChannelCalls, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('AC-7 URL 탭을 떠나면 URL 서비스만 멈추고 MIC 서비스는 건드리지 않는다', (
    tester,
  ) async {
    final urlTts = _RecordingTts();
    final micTts = _RecordingTts();
    setSurface(tester);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          rtmpServerTtsProvider.overrideWithValue(urlTts),
          micServerTtsProvider.overrideWithValue(micTts),
        ],
        child: const MaterialApp(home: ModeSelectScreen()),
      ),
    );

    await tester.tap(find.text('MIC'));
    await tester.pumpAndSettle();

    expect(find.byType(RtmpTranslationTab), findsNothing);
    expect(urlTts.stopCalls, 1);
    expect(micTts.stopCalls, 0);
    expect(micTts.enqueued, isEmpty);
    expect(micTts.spoken, isEmpty);
    expect(micTts.touches, 0);
  });

  testWidgets('AC-8 서버가 한 줄 합성에 실패해도 다음 줄은 읽고 안내·기기 TTS 는 없다', (
    tester,
  ) async {
    final server = _TtsServer()
      ..script.addAll([
        const _Reply(500, {'message': 'x'}),
        _ok(),
      ]);
    final player = _FakePlayer();
    final service = MicServerTtsService(
      ApiConfig.local(),
      httpClient: server,
      player: player,
    );
    await mountTab(tester, service);
    await start(tester);

    wsClient.onText!('a');
    wsClient.onText!('b');
    await settle(tester);

    expect(server.requests, hasLength(2));
    expect(server.bodyOf(0)['text'], 'a');
    expect(server.bodyOf(1)['text'], 'b');
    expect(player.calls.where((c) => c == 'play'), hasLength(1));

    player.complete.add(null);
    await settle(tester);

    expect(find.byType(SnackBar), findsNothing);
    expect(ttsChannelCalls, isEmpty);
    expect(find.text('‣ a'), findsOneWidget);
    expect(find.text('‣ b'), findsOneWidget);
    expect(listView(tester).texts, ['a', 'b']);
    expect(tester.takeException(), isNull);
  });

  group('AC-9 대체 안내', () {
    testWidgets('AC-9 줄 탭 재생이 영어로 대체되면 SnackBar 로 알린다', (tester) async {
      final tts = _RecordingTts()..speakResult = true;
      await mountTab(tester, tts);
      await pickSwahili(tester);
      await start(tester);
      await deliver(tester, 'Habari');

      await tester.tap(find.text('‣ Habari'));
      await settle(tester);

      expect(tts.spoken, [(0, 'Habari', 'sw-KE')]);
      expect(find.text(_swahiliFallbackNotice), findsOneWidget);
    });

    testWidgets('AC-9 줄 탭 재생이 대체되지 않으면 SnackBar 가 없다', (tester) async {
      final tts = _RecordingTts()..speakResult = false;
      await mountTab(tester, tts);
      await pickSwahili(tester);
      await start(tester);
      await deliver(tester, 'Habari');

      await tester.tap(find.text('‣ Habari'));
      await settle(tester);

      expect(tts.spoken, [(0, 'Habari', 'sw-KE')]);
      expect(find.text(_swahiliFallbackNotice), findsNothing);
      expect(find.byType(SnackBar), findsNothing);
    });

    testWidgets('AC-9 자동 읽기가 영어로 대체돼도 SnackBar 는 없다', (tester) async {
      final server = _TtsServer()..script.add(_ok(usedFallback: true));
      final player = _FakePlayer();
      final service = MicServerTtsService(
        ApiConfig.local(),
        httpClient: server,
        player: player,
      );
      await mountTab(tester, service);
      await pickSwahili(tester);
      await start(tester);

      await deliver(tester, 'Habari');
      expect(server.requests, hasLength(1));
      expect(server.bodyOf(0)['language'], 'sw-KE');
      expect(player.calls, contains('play'));

      player.complete.add(null);
      await settle(tester);

      expect(find.byType(SnackBar), findsNothing);
      expect(find.text(_swahiliFallbackNotice), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('AC-11 줄 탭 합성이 서버에서 실패해도 예외·안내 없이 재생 아이콘으로 돌아온다', (
    tester,
  ) async {
    final server = _TtsServer()
      ..script.addAll([
        const _Reply(500, {'message': 'auto'}),
        const _Reply(500, {'message': 'tap'}),
        _ok(),
      ]);
    final player = _FakePlayer();
    final service = MicServerTtsService(
      ApiConfig.local(),
      httpClient: server,
      player: player,
    );
    await mountTab(tester, service);
    await start(tester);
    await deliver(tester, 'a');
    expect(server.requests, hasLength(1), reason: '자동 읽기(실패)');

    await tester.tap(find.text('‣ a'));
    await settle(tester);

    expect(tester.takeException(), isNull);
    expect(server.requests, hasLength(2));
    expect(find.byType(SnackBar), findsNothing);
    expect(service.currentSpeakingIndex, isNull);
    expect(listView(tester).speakingIndex, isNull);
    expect(find.byIcon(Icons.stop), findsNothing);
    expect(find.text('‣ a'), findsOneWidget);

    // The index went back to null, so tapping again is a new play, not a stop.
    await tester.tap(find.text('‣ a'));
    await settle(tester);

    expect(server.requests, hasLength(3));
    expect(server.bodyOf(2)['text'], 'a');
    expect(player.calls, contains('play'));
    expect(listView(tester).speakingIndex, 0);

    player.complete.add(null);
    await settle(tester);
    expect(listView(tester).speakingIndex, isNull);
    expect(tester.takeException(), isNull);
  });
}
