import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mvp/screen_awake.dart';

/// Records every flag change the controller asks the platform for.
class _RecordingPlatform implements ScreenAwakePlatform {
  final List<bool> calls = <bool>[];

  @override
  Future<void> setKeepScreenOn(bool on) async {
    calls.add(on);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('ScreenAwakeController', () {
    // AC-1: the flag follows the owner set — on when it fills, off when it
    // empties, and nothing in between.
    test('AC-1 첫 hold에서만 켜고 마지막 release에서만 끈다', () {
      final platform = _RecordingPlatform();
      final controller = ScreenAwakeController(platform);

      controller.hold('a');
      expect(platform.calls, [true]);
      expect(controller.isHeld, isTrue);

      controller.hold('a');
      expect(platform.calls, [true], reason: '같은 owner의 재hold는 no-op');

      controller.release('x');
      expect(platform.calls, [true], reason: '잡은 적 없는 owner의 release는 no-op');
      expect(controller.isHeld, isTrue);

      controller.hold('b');
      expect(platform.calls, [true], reason: '이미 켜져 있으면 다시 켜지 않는다');

      controller.release('a');
      expect(platform.calls, [true], reason: 'b가 아직 잡고 있다');
      expect(controller.isHeld, isTrue);

      controller.release('b');
      expect(platform.calls, [true, false]);

      controller.release('b');
      expect(platform.calls, [true, false], reason: 'release는 멱등');
      expect(controller.isHeld, isFalse);
    });

    test('AC-1 아무도 잡지 않은 상태의 release는 플랫폼을 건드리지 않는다', () {
      final platform = _RecordingPlatform();
      final controller = ScreenAwakeController(platform);

      expect(controller.isHeld, isFalse);
      controller.release('rtmp');
      controller.release('mic');

      expect(platform.calls, isEmpty);
      expect(controller.isHeld, isFalse);
    });

    test('AC-1 끈 뒤 다시 hold하면 다시 켠다', () {
      final platform = _RecordingPlatform();
      final controller = ScreenAwakeController(platform);

      controller.hold('rtmp');
      controller.release('rtmp');
      controller.hold('mic');

      expect(platform.calls, [true, false, true]);
      expect(controller.isHeld, isTrue);
    });
  });

  group('MethodChannelScreenAwakePlatform', () {
    const channel = MethodChannel('app.neemba.translation/screen_awake');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

    tearDown(() => messenger.setMockMethodCallHandler(channel, null));

    // AC-2: the channel and method names are the contract with MainActivity.kt.
    test('AC-2 enable/disable을 인자 없이 순서대로 보낸다', () async {
      final recorded = <(String, Object?)>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        recorded.add((call.method, call.arguments));
        return null;
      });
      const platform = MethodChannelScreenAwakePlatform();

      await platform.setKeepScreenOn(true);
      await platform.setKeepScreenOn(false);

      expect(recorded, [('enable', null), ('disable', null)]);
      expect(kScreenAwakeChannelName, 'app.neemba.translation/screen_awake');
      expect(kScreenAwakeEnable, 'enable');
      expect(kScreenAwakeDisable, 'disable');
      expect(
        MethodChannelScreenAwakePlatform.channel.name,
        'app.neemba.translation/screen_awake',
      );
    });

    test('AC-2 핸들러가 없어도(iOS·테스트) 예외 없이 끝난다', () async {
      messenger.setMockMethodCallHandler(channel, null);
      const platform = MethodChannelScreenAwakePlatform();

      await expectLater(platform.setKeepScreenOn(true), completes);
      await expectLater(platform.setKeepScreenOn(false), completes);
    });

    test('AC-2 네이티브가 PlatformException을 던져도 삼킨다', () async {
      messenger.setMockMethodCallHandler(channel, (call) async {
        throw PlatformException(code: 'boom');
      });
      const platform = MethodChannelScreenAwakePlatform();

      await expectLater(platform.setKeepScreenOn(true), completes);
    });
  });

  group('isAppForeground', () {
    // AC-3: only resumed, plus the not-yet-known null state, is foreground.
    test('AC-3 null과 resumed만 foreground다', () {
      expect(isAppForeground(null), isTrue);
      expect(isAppForeground(AppLifecycleState.resumed), isTrue);
      expect(isAppForeground(AppLifecycleState.inactive), isFalse);
      expect(isAppForeground(AppLifecycleState.hidden), isFalse);
      expect(isAppForeground(AppLifecycleState.paused), isFalse);
      expect(isAppForeground(AppLifecycleState.detached), isFalse);
    });
  });
}
