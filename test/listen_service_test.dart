import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mvp/listen_service.dart';
import 'package:mvp/provider/listen_service_provider.dart';
import 'package:mvp/screen_awake.dart';

/// Records every platform call as `start:<wireName>` / 'stop' / 'status'.
class _FakeListenPlatform implements ListenServicePlatform {
  bool startResult = true;
  NotificationPermissionStatus permission =
      NotificationPermissionStatus.granted;
  Completer<void>? startGate;
  final List<String> calls = <String>[];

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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const media = ListenServiceType.mediaPlayback;
  const mic = ListenServiceType.microphoneMediaPlayback;

  group('ListenServiceController', () {
    test('AC-101 owner 짝: 첫 start·마지막 stop에서만 플랫폼을 부른다', () async {
      final platform = _FakeListenPlatform();
      final controller = ListenServiceController(platform);
      expect(controller.isHeld, isFalse);
      expect(controller.isRunning, isFalse);

      expect(await controller.start('a', media), isTrue);
      expect(platform.calls, ['start:mediaPlayback']);
      expect(controller.isHeld, isTrue);
      expect(controller.isRunning, isTrue);

      expect(await controller.start('a', media), isTrue);
      expect(platform.calls, ['start:mediaPlayback'], reason: '같은 owner 재start는 no-op');

      controller.stop('x');
      await pumpEventQueue();
      expect(platform.calls, ['start:mediaPlayback'], reason: '모르는 owner stop은 no-op');
      expect(controller.isHeld, isTrue);
      expect(controller.isRunning, isTrue);

      controller.stop('a');
      expect(controller.isHeld, isFalse);
      expect(controller.isRunning, isFalse);
      await pumpEventQueue();
      expect(platform.calls, ['start:mediaPlayback', 'stop']);

      controller.stop('a');
      await pumpEventQueue();
      expect(platform.calls, ['start:mediaPlayback', 'stop'], reason: 'stop은 멱등');
    });

    test('AC-101 경계: 다 내려간 뒤 다른 owner가 start하면 다시 띄운다', () async {
      final platform = _FakeListenPlatform();
      final controller = ListenServiceController(platform);

      await controller.start('a', media);
      controller.stop('a');
      expect(await controller.start('b', media), isTrue);
      await pumpEventQueue();

      expect(platform.calls, ['start:mediaPlayback', 'stop', 'start:mediaPlayback']);
      expect(controller.isRunning, isTrue);
    });

    test('AC-101 경계: 아무도 없을 때 stop은 플랫폼을 건드리지 않는다', () async {
      final platform = _FakeListenPlatform();
      final controller = ListenServiceController(platform);

      controller.stop('rtmp');
      controller.stop('mic');
      await pumpEventQueue();

      expect(platform.calls, isEmpty);
      expect(controller.isHeld, isFalse);
    });

    test('AC-102 실패한 start는 false·미실행이지만 owner는 잡고 stop은 보낸다', () async {
      final platform = _FakeListenPlatform()..startResult = false;
      final controller = ListenServiceController(platform);

      expect(await controller.start('a', media), isFalse);
      expect(controller.isRunning, isFalse);
      expect(controller.isHeld, isTrue);

      controller.stop('a');
      await pumpEventQueue();
      expect(platform.calls, ['start:mediaPlayback', 'stop']);
      expect(controller.isHeld, isFalse);
    });

    test('AC-103 start 응답 전에 stop하면 stop은 start 뒤에 나가고 isRunning은 false', () async {
      final platform = _FakeListenPlatform()..startGate = Completer<void>();
      final controller = ListenServiceController(platform);

      final pending = controller.start('a', media);
      // Owner is registered synchronously, before any await.
      expect(controller.isHeld, isTrue);
      await pumpEventQueue();
      expect(platform.calls, ['start:mediaPlayback']);

      controller.stop('a');
      expect(controller.isRunning, isFalse);
      expect(controller.isHeld, isFalse);
      await pumpEventQueue();
      expect(platform.calls, ['start:mediaPlayback'], reason: 'stop은 start 응답 뒤에 줄 선다');

      platform.startGate!.complete();
      expect(await pending, isFalse, reason: 'owner가 이미 떠났다');
      await pumpEventQueue();

      expect(platform.calls, ['start:mediaPlayback', 'stop']);
      expect(controller.isRunning, isFalse, reason: 'start가 true여도 owner가 없으면 미실행');
    });

    test('AC-104 effectiveListenServiceType: 하나라도 mic이면 mic', () {
      expect(effectiveListenServiceType([media]), media);
      expect(effectiveListenServiceType([mic]), mic);
      expect(effectiveListenServiceType([media, mic]), mic);
      expect(effectiveListenServiceType([mic, media]), mic);
      expect(effectiveListenServiceType([media, media]), media);
    });

    test('AC-104 media 보유 중 mic start는 상향하고, mic이 떠나도 하향하지 않는다', () async {
      final platform = _FakeListenPlatform();
      final controller = ListenServiceController(platform);

      await controller.start('rtmp', media);
      await controller.start('mic', mic);
      expect(platform.calls, ['start:mediaPlayback', 'start:microphoneMediaPlayback']);

      controller.stop('mic');
      await pumpEventQueue();
      expect(
        platform.calls,
        ['start:mediaPlayback', 'start:microphoneMediaPlayback'],
        reason: '남은 owner는 현재 타입을 유지한다',
      );
      expect(controller.isHeld, isTrue);
      expect(controller.isRunning, isTrue);

      controller.stop('rtmp');
      await pumpEventQueue();
      expect(platform.calls.last, 'stop');
      expect(platform.calls.where((c) => c == 'stop').length, 1);
    });

    test('AC-104 경계: mic 보유 중 media start는 이미 덮이므로 호출 없음', () async {
      final platform = _FakeListenPlatform();
      final controller = ListenServiceController(platform);

      await controller.start('mic', mic);
      await controller.start('rtmp', media);

      expect(platform.calls, ['start:microphoneMediaPlayback']);
      expect(controller.isRunning, isTrue);
    });

    test('AC-121 notificationPermissionStatus는 플랫폼 값을 그대로 돌려준다', () async {
      final platform = _FakeListenPlatform()
        ..permission = NotificationPermissionStatus.denied;
      final controller = ListenServiceController(platform);

      expect(
        await controller.notificationPermissionStatus(),
        NotificationPermissionStatus.denied,
      );
      expect(platform.calls, ['status']);
      expect(controller.isHeld, isFalse, reason: '상태 읽기는 서비스를 띄우지 않는다');
    });
  });

  group('MethodChannelListenServicePlatform', () {
    const channel = MethodChannel('app.neemba.translation/listen_service');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

    tearDown(() => messenger.setMockMethodCallHandler(channel, null));

    test('AC-105 채널·메서드 이름과 인자가 MainActivity와의 계약이다', () async {
      final methods = <String>[];
      final args = <Object?>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        methods.add(call.method);
        args.add(call.arguments);
        switch (call.method) {
          case 'start':
            return true;
          case 'notificationPermissionStatus':
            return 'granted';
        }
        return null;
      });
      const platform = MethodChannelListenServicePlatform();

      expect(await platform.start(ListenServiceType.mediaPlayback), isTrue);
      expect(
        await platform.start(ListenServiceType.microphoneMediaPlayback),
        isTrue,
      );
      await platform.stop();
      expect(
        await platform.notificationPermissionStatus(),
        NotificationPermissionStatus.granted,
      );

      expect(methods, ['start', 'start', 'stop', 'notificationPermissionStatus']);
      expect(args[0], {'type': 'mediaPlayback'});
      expect(args[1], {'type': 'microphoneMediaPlayback'});
      expect(args[2], isNull);
      expect(args[3], isNull);
      // No permission-request method exists on the Dart side.
      expect(methods.toSet(), {'start', 'stop', 'notificationPermissionStatus'});

      expect(kListenServiceChannelName, 'app.neemba.translation/listen_service');
      expect(MethodChannelListenServicePlatform.channel.name, kListenServiceChannelName);
      expect(kListenServiceStart, 'start');
      expect(kListenServiceStop, 'stop');
      expect(kListenServiceNotificationStatus, 'notificationPermissionStatus');
      expect(ListenServiceType.mediaPlayback.wireName, 'mediaPlayback');
      expect(
        ListenServiceType.microphoneMediaPlayback.wireName,
        'microphoneMediaPlayback',
      );
    });

    test('AC-105 권한 상태 응답 매핑: granted·denied·그 밖', () async {
      Object? reply;
      messenger.setMockMethodCallHandler(channel, (call) async => reply);
      const platform = MethodChannelListenServicePlatform();

      reply = 'granted';
      expect(await platform.notificationPermissionStatus(), NotificationPermissionStatus.granted);
      reply = 'denied';
      expect(await platform.notificationPermissionStatus(), NotificationPermissionStatus.denied);
      reply = 'whatever';
      expect(await platform.notificationPermissionStatus(), NotificationPermissionStatus.unavailable);
      reply = null;
      expect(await platform.notificationPermissionStatus(), NotificationPermissionStatus.unavailable);
    });

    test('AC-105 start 응답 false는 false', () async {
      messenger.setMockMethodCallHandler(channel, (call) async => false);
      const platform = MethodChannelListenServicePlatform();

      expect(await platform.start(ListenServiceType.mediaPlayback), isFalse);
    });

    test('AC-106 핸들러가 없어도(iOS·테스트) 던지지 않는다', () async {
      messenger.setMockMethodCallHandler(channel, null);
      const platform = MethodChannelListenServicePlatform();

      expect(await platform.start(ListenServiceType.mediaPlayback), isFalse);
      await expectLater(platform.stop(), completes);
      expect(
        await platform.notificationPermissionStatus(),
        NotificationPermissionStatus.unavailable,
      );
    });

    test('AC-106 PlatformException을 삼킨다', () async {
      messenger.setMockMethodCallHandler(channel, (call) async {
        throw PlatformException(code: 'boom');
      });
      const platform = MethodChannelListenServicePlatform();

      expect(await platform.start(ListenServiceType.microphoneMediaPlayback), isFalse);
      await expectLater(platform.stop(), completes);
      expect(
        await platform.notificationPermissionStatus(),
        NotificationPermissionStatus.unavailable,
      );
    });

    test('AC-106 start 응답 null은 false', () async {
      messenger.setMockMethodCallHandler(channel, (call) async => null);
      const platform = MethodChannelListenServicePlatform();

      expect(await platform.start(ListenServiceType.mediaPlayback), isFalse);
    });
  });

  group('wsForegroundFor', () {
    const states = <AppLifecycleState?>[
      null,
      AppLifecycleState.resumed,
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
      AppLifecycleState.detached,
    ];

    test('AC-107 서비스 실행 중이면 모든 생명주기에서 true', () {
      for (final s in states) {
        expect(wsForegroundFor(lifecycle: s, serviceRunning: true), isTrue, reason: '$s');
      }
    });

    test('AC-107 서비스가 없으면 null·resumed만 true (isAppForeground와 같다)', () {
      expect(wsForegroundFor(lifecycle: null, serviceRunning: false), isTrue);
      expect(wsForegroundFor(lifecycle: AppLifecycleState.resumed, serviceRunning: false), isTrue);
      expect(wsForegroundFor(lifecycle: AppLifecycleState.inactive, serviceRunning: false), isFalse);
      expect(wsForegroundFor(lifecycle: AppLifecycleState.hidden, serviceRunning: false), isFalse);
      expect(wsForegroundFor(lifecycle: AppLifecycleState.paused, serviceRunning: false), isFalse);
      expect(wsForegroundFor(lifecycle: AppLifecycleState.detached, serviceRunning: false), isFalse);
      for (final s in states) {
        expect(
          wsForegroundFor(lifecycle: s, serviceRunning: false),
          isAppForeground(s),
          reason: '$s',
        );
      }
    });
  });

  group('1회 안내', () {
    const denied = NotificationPermissionStatus.denied;
    const granted = NotificationPermissionStatus.granted;
    const unavailable = NotificationPermissionStatus.unavailable;

    test('AC-121 notificationNoticeDue 진리표', () {
      expect(notificationNoticeDue(status: denied, alreadyShown: false), isTrue);
      expect(notificationNoticeDue(status: denied, alreadyShown: true), isFalse);
      expect(notificationNoticeDue(status: granted, alreadyShown: false), isFalse);
      expect(notificationNoticeDue(status: granted, alreadyShown: true), isFalse);
      expect(notificationNoticeDue(status: unavailable, alreadyShown: false), isFalse);
      expect(notificationNoticeDue(status: unavailable, alreadyShown: true), isFalse);
    });

    test('AC-121 claimNotificationNotice는 denied에서 한 번만 true', () {
      final controller = ListenServiceController(_FakeListenPlatform());

      expect(controller.claimNotificationNotice(denied), isTrue);
      expect(controller.claimNotificationNotice(denied), isFalse);
      expect(controller.claimNotificationNotice(denied), isFalse);
    });

    test('AC-121 granted·unavailable은 false이고 기회를 소비하지 않는다', () {
      final controller = ListenServiceController(_FakeListenPlatform());

      expect(controller.claimNotificationNotice(granted), isFalse);
      expect(controller.claimNotificationNotice(unavailable), isFalse);
      expect(controller.claimNotificationNotice(denied), isTrue);
      expect(controller.claimNotificationNotice(granted), isFalse);
    });

    test('AC-121 컨트롤러마다 따로 센다(앱 실행 = 컨트롤러 수명)', () {
      final first = ListenServiceController(_FakeListenPlatform());
      final second = ListenServiceController(_FakeListenPlatform());

      expect(first.claimNotificationNotice(denied), isTrue);
      expect(second.claimNotificationNotice(denied), isTrue);
    });

    test('AC-121 안내 문구는 설계 원문 그대로', () {
      expect(
        kNotificationPermissionNotice,
        'Translation may stop when the screen is off. Allow Neemba notifications in Settings.',
      );
    });
  });

  group('listenServiceProvider', () {
    test('AC-121 한 컨테이너에서 컨트롤러는 하나다(두 탭이 안내 1회를 공유)', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);

      final a = container.read(listenServiceProvider);
      final b = container.read(listenServiceProvider);

      expect(identical(a, b), isTrue);
      expect(a.claimNotificationNotice(NotificationPermissionStatus.denied), isTrue);
      expect(b.claimNotificationNotice(NotificationPermissionStatus.denied), isFalse);
    });
  });
}
