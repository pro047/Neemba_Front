import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_audio_capture/flutter_audio_capture.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:mvp/api_config.dart';
import 'package:mvp/audio_capture_service.dart';
import 'package:mvp/mic_server_tts_service.dart';
import 'package:mvp/mic_translation_tab.dart';
import 'package:mvp/provider/screen_change_provider.dart';
import 'package:mvp/rtmp_translation_tab.dart';
import 'package:mvp/subtitle_list_view.dart';
import 'package:mvp/tts_service.dart';

/// One tab under test: how to build it, where its subtitle box is, and which
/// screen-flow provider puts it on the in-session screen.
class _TabCase {
  const _TabCase(this.label, this.build, this.type, this.boxKey, this.flow);

  final String label;
  final Widget Function() build;
  final Type type;
  final Key boxKey;
  final AsyncNotifierProvider<ScreenFlowController, ScreenFlowState> flow;
}

const _padding = 16.0;
const _tolerance = 0.5;

void main() {
  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    // Hermetic: ApiConfig.local() reads dotenv; port 1 reaches nothing.
    dotenv.loadFromString(envString: 'HOST=http://127.0.0.1:1');

    // Plugin constructors (FlutterTts, AudioPlayer) call their channels.
    // Unmocked, the MissingPluginException lands after the body and fails
    // whichever test is finishing.
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    for (final name in const [
      'flutter_tts',
      'xyz.luan/audioplayers.global',
      'xyz.luan/audioplayers',
    ]) {
      messenger.setMockMethodCallHandler(
        MethodChannel(name),
        (call) async => null,
      );
    }
  });

  final rtmp = _TabCase(
    'URL',
    () => RtmpTranslationTab(service: TextToSpeechService(FlutterTts())),
    RtmpTranslationTab,
    RtmpTranslationTab.subtitleBoxKey,
    rtmpScreenFlowProvider,
  );

  final mic = _TabCase(
    'MIC',
    () {
      final config = ApiConfig.local();
      return MicTranslationTab(
        audioCapture: AudioCaptureService(FlutterAudioCapture()),
        micTtsService: MicServerTtsService(config, player: null),
      );
    },
    MicTranslationTab,
    MicTranslationTab.subtitleBoxKey,
    micScreenFlowProvider,
  );

  // Mirrors the app's head: AppBar plus the 40px tab strip from
  // lib/mode_select_screen.dart, so the body height matches the real screen.
  Widget hostFor(Widget child) => ProviderScope(
    child: MaterialApp(
      home: Scaffold(
        appBar: AppBar(
          title: const Text('Neemba'),
          bottom: const PreferredSize(
            preferredSize: Size.fromHeight(40),
            child: SizedBox(height: 40),
          ),
        ),
        body: child,
      ),
    ),
  );

  void setSurface(
    WidgetTester tester,
    Size size, {
    double bottomInset = 0,
  }) {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    tester.view.padding = FakeViewPadding(bottom: bottomInset);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPadding);
  }

  /// Mounts the tab and moves it to the in-session (succeed) screen, which is
  /// the only view this feature changes.
  Future<void> mountInSession(WidgetTester tester, _TabCase tab) async {
    await tester.pumpWidget(hostFor(tab.build()));
    final container = ProviderScope.containerOf(
      tester.element(find.byType(tab.type)),
    );
    container.read(tab.flow.notifier).start();
    await tester.pump();
    expect(
      container.read(tab.flow).value?.status,
      ScreenState.succeed,
      reason: '세션 진행 화면에 들어가지 못하면 아래 단언은 의미가 없다',
    );
  }

  Rect boxRect(WidgetTester tester, _TabCase tab) =>
      tester.getRect(find.byKey(tab.boxKey));

  Rect bodyRect(WidgetTester tester, _TabCase tab) =>
      tester.getRect(find.byType(tab.type));

  void expectBoxHoldsSubtitles(_TabCase tab) {
    // The key must sit on the bordered box that wraps the list, not elsewhere.
    expect(
      find.descendant(
        of: find.byKey(tab.boxKey),
        matching: find.byType(SubtitleListView),
      ),
      findsOneWidget,
    );
  }

  // AC-1 (URL) / AC-2 (MIC): small phone, no overflow, a non-empty box that
  // reaches the bottom margin.
  for (final (ac, tab) in [('AC-1', rtmp), ('AC-2', mic)]) {
    testWidgets('$ac ${tab.label} 탭 360x640 에서 오류 없이 자막 상자가 그려진다', (
      tester,
    ) async {
      setSurface(tester, const Size(360, 640));
      await mountInSession(tester, tab);

      expect(tester.takeException(), isNull);
      expectBoxHoldsSubtitles(tab);
      final box = boxRect(tester, tab);
      expect(box.height, greaterThan(0));
      expect(
        box.bottom,
        closeTo(bodyRect(tester, tab).bottom - _padding, _tolerance),
        reason: '작은 화면에서도 상자 아래쪽 끝이 본문 하단 여백에 맞아야 한다',
      );
    });
  }

  // AC-3 (URL) / AC-4 (MIC): tall phone, box bottom == body bottom - 16.
  for (final (ac, tab) in [('AC-3', rtmp), ('AC-4', mic)]) {
    testWidgets('$ac ${tab.label} 탭 412x915 에서 자막 상자 아래 끝이 본문 끝 - 16 이다', (
      tester,
    ) async {
      setSurface(tester, const Size(412, 915));
      await mountInSession(tester, tab);

      expect(tester.takeException(), isNull);
      expectBoxHoldsSubtitles(tab);
      final box = boxRect(tester, tab);
      final body = bodyRect(tester, tab);
      expect(box.bottom, closeTo(body.bottom - _padding, _tolerance));
      // Width is unchanged by this feature: full width inside the 16px padding.
      expect(box.left, closeTo(body.left + _padding, _tolerance));
      expect(box.right, closeTo(body.right - _padding, _tolerance));
    });
  }

  // AC-5 (URL) / AC-6 (MIC): the box grows with the screen. Resizing the same
  // mounted tab also checks that the box re-lays out rather than keeping its
  // first height.
  for (final (ac, tab) in [('AC-5', rtmp), ('AC-6', mic)]) {
    testWidgets('$ac ${tab.label} 탭 412x915 상자가 360x640 상자보다 높다', (
      tester,
    ) async {
      setSurface(tester, const Size(360, 640));
      await mountInSession(tester, tab);
      final small = boxRect(tester, tab).height;

      tester.view.physicalSize = const Size(412, 915);
      await tester.pump();
      final large = boxRect(tester, tab).height;

      expect(tester.takeException(), isNull);
      expect(large, greaterThan(small));
    });

    // AC-5/AC-6 boundary: at a fixed width the fixed widgets keep their height,
    // so every extra pixel of body height must go to the subtitle box.
    testWidgets('$ac 경계 ${tab.label} 탭 폭이 같으면 늘어난 높이 275 가 전부 상자로 간다', (
      tester,
    ) async {
      setSurface(tester, const Size(360, 640));
      await mountInSession(tester, tab);
      final small = boxRect(tester, tab).height;

      tester.view.physicalSize = const Size(360, 915);
      await tester.pump();
      final large = boxRect(tester, tab).height;

      expect(tester.takeException(), isNull);
      expect(large - small, closeTo(915 - 640, _tolerance));
    });
  }

  // AC-9: bottom-only SafeArea lifts the box above the system navigation bar.
  for (final tab in [rtmp, mic]) {
    testWidgets('AC-9 ${tab.label} 탭 하단 인셋 48 이면 상자 아래 끝이 본문 끝 - 16 - 48 이다', (
      tester,
    ) async {
      setSurface(tester, const Size(412, 915), bottomInset: 48);
      await mountInSession(tester, tab);

      expect(tester.takeException(), isNull);
      final box = boxRect(tester, tab);
      final body = bodyRect(tester, tab);
      expect(box.bottom, closeTo(body.bottom - _padding - 48, _tolerance));
    });

    // AC-9 boundary: the top is not inset twice — the AppBar already owns it,
    // so a top inset must not push the box's top edge down.
    testWidgets('AC-9 경계 ${tab.label} 탭 상단 인셋은 자막 상자 위치를 바꾸지 않는다', (
      tester,
    ) async {
      setSurface(tester, const Size(412, 915));
      await mountInSession(tester, tab);
      final withoutTop = boxRect(tester, tab);

      tester.view.padding = const FakeViewPadding(top: 24);
      await tester.pump();
      final body = bodyRect(tester, tab);
      final withTop = boxRect(tester, tab);

      expect(tester.takeException(), isNull);
      // The AppBar grows by the status-bar inset, so the body (and the box
      // top) shift down by exactly that; the box bottom stays at body - 16.
      expect(withTop.bottom, closeTo(body.bottom - _padding, _tolerance));
      expect(
        withTop.top - withoutTop.top,
        closeTo(24, _tolerance),
        reason: '탭 쪽에서 위 인셋을 한 번 더 적용하면 48 이 밀린다',
      );
    });
  }
}
