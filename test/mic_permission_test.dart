import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mvp/diagnostics.dart';
import 'package:mvp/mic_permission.dart';

/// Records calls and replies with whatever the test sets. [toThrow] wins over
/// [reply].
class _FakePlatform implements MicPermissionPlatform {
  _FakePlatform({this.reply, this.toThrow, this.settingsThrow});

  Object? reply;
  Object? toThrow;
  Object? settingsThrow;
  int requestCalls = 0;
  int openSettingsCalls = 0;

  @override
  Future<Object?> requestMicPermission() async {
    requestCalls++;
    final error = toThrow;
    if (error != null) throw error;
    return reply;
  }

  @override
  Future<void> openAppSettings() async {
    openSettingsCalls++;
    final error = settingsThrow;
    if (error != null) throw error;
  }
}

const MethodChannel _listenChannel = MethodChannel(
  'app.neemba.translation/listen_service',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('classifyMicPermissionReply', () {
    // AC-1: the table in DESIGN 5절, [결정] 3 = 예 (cancelled → denied).
    final cases = <(String, Object?, MicPermissionStatus)>[
      ('granted only', {'granted': true}, MicPermissionStatus.granted),
      (
        'granted wins over cancelled',
        {'granted': true, 'cancelled': true},
        MicPermissionStatus.granted,
      ),
      (
        'cancelled (empty result) is a soft denial',
        {'granted': false, 'cancelled': true, 'canAskAgain': false},
        MicPermissionStatus.denied,
      ),
      (
        'denied, can ask again',
        {'granted': false, 'cancelled': false, 'canAskAgain': true},
        MicPermissionStatus.denied,
      ),
      (
        'denied, cannot ask again',
        {
          'granted': false,
          'cancelled': false,
          'canAskAgain': false,
          'deniedBefore': true,
        },
        MicPermissionStatus.permanentlyDenied,
      ),
      ('granted false only', {'granted': false}, MicPermissionStatus.denied),
      ('empty map', <String, Object?>{}, MicPermissionStatus.denied),
      ('null', null, MicPermissionStatus.denied),
      ('string', 'granted', MicPermissionStatus.denied),
      ('int', 42, MicPermissionStatus.denied),
      (
        'granted as string',
        {'granted': 'yes'},
        MicPermissionStatus.denied,
      ),
      // Boundaries beyond the table, all derived from rules 1-4.
      (
        'canAskAgain missing → denied (rule 4)',
        {'granted': false, 'cancelled': false},
        MicPermissionStatus.denied,
      ),
      (
        'cancelled missing, canAskAgain false, denied before → permanentlyDenied',
        {'granted': false, 'canAskAgain': false, 'deniedBefore': true},
        MicPermissionStatus.permanentlyDenied,
      ),
      (
        'canAskAgain as string "false" is a wrong type → denied (rule 4)',
        {'granted': false, 'cancelled': false, 'canAskAgain': 'false'},
        MicPermissionStatus.denied,
      ),
      (
        'granted true wins over canAskAgain false',
        {'granted': true, 'canAskAgain': false},
        MicPermissionStatus.granted,
      ),
      (
        'codec-shaped Map<Object?, Object?> is read like any Map',
        <Object?, Object?>{
          'granted': false,
          'cancelled': false,
          'canAskAgain': false,
          'deniedBefore': true,
        },
        MicPermissionStatus.permanentlyDenied,
      ),
      ('list is not a Map', [true], MicPermissionStatus.denied),
    ];

    for (final (name, reply, expected) in cases) {
      test('AC-1 $name → ${expected.name}', () {
        expect(classifyMicPermissionReply(reply), expected);
      });
    }
  });

  group('micPermissionNotice', () {
    // AC-2
    test('AC-2 granted → null', () {
      expect(micPermissionNotice(MicPermissionStatus.granted), isNull);
    });

    test('AC-2 denied → US-1 문구, 설정 버튼 없음', () {
      final notice = micPermissionNotice(MicPermissionStatus.denied)!;
      expect(
        notice.message,
        'Microphone permission is needed to start translation.',
      );
      expect(notice.offerSettings, isFalse);
    });

    test('AC-2 permanentlyDenied → US-2 문구, 설정 버튼 있음', () {
      final notice = micPermissionNotice(
        MicPermissionStatus.permanentlyDenied,
      )!;
      expect(notice.message, 'Microphone permission is off. Allow it in Settings.');
      expect(notice.offerSettings, isTrue);
    });

    test('AC-2 문구 상수가 확정 문구와 같다', () {
      expect(
        kMicPermissionNeededMessage,
        'Microphone permission is needed to start translation.',
      );
      expect(
        kMicPermissionOffMessage,
        'Microphone permission is off. Allow it in Settings.',
      );
      expect(kMicPermissionSettingsAction, 'Settings');
    });
  });

  group('MicPermissionGate', () {
    // AC-3
    for (final (reply, expected) in <(Object?, MicPermissionStatus)>[
      ({'granted': true}, MicPermissionStatus.granted),
      (
        {'granted': false, 'cancelled': false, 'canAskAgain': true},
        MicPermissionStatus.denied,
      ),
      (
        {
          'granted': false,
          'cancelled': false,
          'canAskAgain': false,
          'deniedBefore': true,
        },
        MicPermissionStatus.permanentlyDenied,
      ),
    ]) {
      test('AC-3 응답 $reply → ${expected.name}, 플랫폼 호출 1회', () async {
        final platform = _FakePlatform(reply: reply);
        final gate = MicPermissionGate(platform);

        expect(await gate.ensure(), expected);
        expect(platform.requestCalls, 1);
        expect(platform.openSettingsCalls, 0);
      });
    }

    for (final (label, error) in <(String, Object)>[
      ('PlatformException', PlatformException(code: 'boom')),
      ('MissingPluginException', MissingPluginException('no handler')),
      ('StateError', StateError('bad state')),
    ]) {
      test('AC-3 플랫폼이 $label 을 던지면 denied 이고 ensure 는 던지지 않는다', () async {
        final platform = _FakePlatform(toThrow: error);
        final gate = MicPermissionGate(platform);

        expect(await gate.ensure(), MicPermissionStatus.denied);
        expect(platform.requestCalls, 1);
      });
    }

    test('AC-3 openAppSettings 는 플랫폼에 1회 위임한다', () async {
      final platform = _FakePlatform(reply: null);
      await MicPermissionGate(platform).openAppSettings();
      expect(platform.openSettingsCalls, 1);
      expect(platform.requestCalls, 0);
    });

    test('AC-3 openAppSettings 는 플랫폼이 던져도 던지지 않는다', () async {
      final platform = _FakePlatform(
        settingsThrow: PlatformException(code: 'unavailable'),
      );
      await expectLater(
        MicPermissionGate(platform).openAppSettings(),
        completes,
      );
      expect(platform.openSettingsCalls, 1);
    });

    test('AC-3 생성만으로는 플랫폼을 부르지 않는다', () {
      final platform = _FakePlatform(reply: {'granted': true});
      MicPermissionGate(platform);
      expect(platform.requestCalls, 0);
      expect(platform.openSettingsCalls, 0);
    });

    test('AC-3 ensure 를 두 번 부르면 플랫폼도 두 번 부른다 (캐시 없음)', () async {
      final platform = _FakePlatform(
        reply: {'granted': false, 'cancelled': false, 'canAskAgain': true},
      );
      final gate = MicPermissionGate(platform);
      expect(await gate.ensure(), MicPermissionStatus.denied);
      platform.reply = {'granted': true};
      expect(await gate.ensure(), MicPermissionStatus.granted);
      expect(platform.requestCalls, 2);
    });
  });

  group('MethodChannelMicPermissionPlatform', () {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    late List<String> methods;

    setUp(() {
      methods = <String>[];
    });

    tearDown(() {
      messenger.setMockMethodCallHandler(_listenChannel, null);
    });

    // AC-4
    test('AC-4 채널 이름이 listen_service 와 같다', () {
      expect(
        MethodChannelMicPermissionPlatform.channel.name,
        'app.neemba.translation/listen_service',
      );
      expect(kMicPermissionRequest, 'micPermissionRequest');
      expect(kOpenAppSettings, 'openAppSettings');
    });

    test('AC-4 requestMicPermission 은 micPermissionRequest 를 1회 부르고 Map 을 그대로 돌려준다', () async {
      messenger.setMockMethodCallHandler(_listenChannel, (call) async {
        methods.add(call.method);
        return {'granted': false, 'cancelled': false, 'canAskAgain': true};
      });

      final reply =
          await const MethodChannelMicPermissionPlatform().requestMicPermission();

      expect(methods, ['micPermissionRequest']);
      expect(reply, {'granted': false, 'cancelled': false, 'canAskAgain': true});
    });

    test('AC-4 openAppSettings 는 openAppSettings 를 1회 부른다', () async {
      messenger.setMockMethodCallHandler(_listenChannel, (call) async {
        methods.add(call.method);
        return null;
      });

      await const MethodChannelMicPermissionPlatform().openAppSettings();

      expect(methods, ['openAppSettings']);
    });

    test('AC-4 채널 응답이 Gate 를 거치면 AC-1 규칙대로 분류된다', () async {
      messenger.setMockMethodCallHandler(_listenChannel, (call) async {
        methods.add(call.method);
        return {
          'granted': false,
          'cancelled': false,
          'canAskAgain': false,
          'deniedBefore': true,
        };
      });

      final status = await MicPermissionGate(
        const MethodChannelMicPermissionPlatform(),
      ).ensure();

      expect(status, MicPermissionStatus.permanentlyDenied);
      expect(methods, ['micPermissionRequest']);
    });

    test('AC-4 핸들러가 없으면 Gate.ensure 는 denied (iOS 와 같은 경로)', () async {
      final status = await MicPermissionGate(
        const MethodChannelMicPermissionPlatform(),
      ).ensure();
      expect(status, MicPermissionStatus.denied);
    });

    test('AC-4 핸들러가 PlatformException 을 던지면 Gate.ensure 는 denied', () async {
      messenger.setMockMethodCallHandler(_listenChannel, (call) async {
        throw PlatformException(code: 'pending');
      });
      final status = await MicPermissionGate(
        const MethodChannelMicPermissionPlatform(),
      ).ensure();
      expect(status, MicPermissionStatus.denied);
    });

    test('AC-4 핸들러가 없어도 Gate.openAppSettings 는 던지지 않는다', () async {
      await expectLater(
        MicPermissionGate(const MethodChannelMicPermissionPlatform())
            .openAppSettings(),
        completes,
      );
    });
  });

  group('mic.permission 진단', () {
    late Directory dir;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('mic_permission');
      installDiagnostics(Diagnostics(directory: dir));
    });

    tearDown(() async {
      resetDiagnostics();
      await dir.delete(recursive: true);
    });

    Future<List<String>> permissionLines() async {
      final all = await diagnostics!.readAll();
      return all
          .split('\n')
          .where((l) => l.contains(' mic.permission '))
          .toList();
    }

    // AC-5
    test('AC-5 거부(canAskAgain=true) → mic.permission 1줄, result=denied', () async {
      final gate = MicPermissionGate(
        _FakePlatform(
          reply: {'granted': false, 'cancelled': false, 'canAskAgain': true},
        ),
      );
      expect(await gate.ensure(), MicPermissionStatus.denied);

      final lines = await permissionLines();
      expect(lines, hasLength(1));
      expect(lines.single, contains(' result=denied'));
      expect(lines.single, contains(' cancelled=false'));
      expect(lines.single, contains(' canAskAgain=true'));
    });

    test('AC-5 영구 거부(canAskAgain=false) → result=permanentlyDenied', () async {
      final gate = MicPermissionGate(
        _FakePlatform(
          reply: {
            'granted': false,
            'cancelled': false,
            'canAskAgain': false,
            'deniedBefore': true,
          },
        ),
      );
      expect(await gate.ensure(), MicPermissionStatus.permanentlyDenied);

      final lines = await permissionLines();
      expect(lines, hasLength(1));
      expect(lines.single, contains(' result=permanentlyDenied'));
      expect(lines.single, contains(' cancelled=false'));
      expect(lines.single, contains(' canAskAgain=false'));
    });

    test('AC-5 취소(빈 결과) → result=denied, cancelled=true', () async {
      final gate = MicPermissionGate(
        _FakePlatform(
          reply: {'granted': false, 'cancelled': true, 'canAskAgain': false},
        ),
      );
      expect(await gate.ensure(), MicPermissionStatus.denied);

      final lines = await permissionLines();
      expect(lines, hasLength(1));
      expect(lines.single, contains(' result=denied'));
      expect(lines.single, contains(' cancelled=true'));
      expect(lines.single, contains(' canAskAgain=false'));
    });

    test('AC-5 허용 → mic.permission 0줄', () async {
      final gate = MicPermissionGate(_FakePlatform(reply: {'granted': true}));
      expect(await gate.ensure(), MicPermissionStatus.granted);

      expect(await permissionLines(), isEmpty);
    });

    test('AC-5 Map 이 아닌 응답 → result=denied, 원인값은 <null>', () async {
      final gate = MicPermissionGate(_FakePlatform(reply: 'garbage'));
      expect(await gate.ensure(), MicPermissionStatus.denied);

      final lines = await permissionLines();
      expect(lines, hasLength(1));
      expect(lines.single, contains(' result=denied'));
      expect(lines.single, contains(' cancelled=<null>'));
      expect(lines.single, contains(' canAskAgain=<null>'));
    });

    test('AC-5 플랫폼이 던져도 result=denied 1줄', () async {
      final gate = MicPermissionGate(
        _FakePlatform(toThrow: PlatformException(code: 'boom')),
      );
      expect(await gate.ensure(), MicPermissionStatus.denied);

      final lines = await permissionLines();
      expect(lines, hasLength(1));
      expect(lines.single, contains(' result=denied'));
    });
  });

  // mic-permission-cancel: DESIGN §6 table rows, named by row number.
  const Map<String, Object?> row4BackFromNever = {
    'granted': false,
    'cancelled': false,
    'canAskAgain': false,
    'canAskAgainBefore': false,
    'deniedBefore': false,
  };
  const Map<String, Object?> row6FixedThenStart = {
    'granted': false,
    'cancelled': false,
    'canAskAgain': false,
    'canAskAgainBefore': false,
    'deniedBefore': true,
  };

  group('classifyMicPermissionReply (before facts)', () {
    // AC-21: DESIGN §6, all 9 rows. '*' cells are filled with the value most
    // likely to break the rule order.
    final rows = <(String, Object?, MicPermissionStatus)>[
      (
        'row1 granted wins over everything',
        {
          'granted': true,
          'cancelled': true,
          'canAskAgain': false,
          'canAskAgainBefore': true,
          'deniedBefore': true,
        },
        MicPermissionStatus.granted,
      ),
      (
        'row2 empty result stays denied even with a record (FR-5)',
        {
          'granted': false,
          'cancelled': true,
          'canAskAgain': false,
          'canAskAgainBefore': true,
          'deniedBefore': true,
        },
        MicPermissionStatus.denied,
      ),
      (
        'row3 first denial (can ask again)',
        {
          'granted': false,
          'cancelled': false,
          'canAskAgain': true,
          'canAskAgainBefore': true,
          'deniedBefore': true,
        },
        MicPermissionStatus.denied,
      ),
      (
        'row4 back from never-denied is denied (defect 1)',
        row4BackFromNever,
        MicPermissionStatus.denied,
      ),
      (
        'row5 second denial',
        {
          'granted': false,
          'cancelled': false,
          'canAskAgain': false,
          'canAskAgainBefore': true,
          'deniedBefore': false,
        },
        MicPermissionStatus.permanentlyDenied,
      ),
      (
        'row6 Start in do-not-ask-again state',
        row6FixedThenStart,
        MicPermissionStatus.permanentlyDenied,
      ),
      (
        'row7 before keys missing → denied',
        {'granted': false, 'cancelled': false, 'canAskAgain': false},
        MicPermissionStatus.denied,
      ),
      (
        'row8 before keys as strings are a wrong type → denied',
        {
          'granted': false,
          'cancelled': false,
          'canAskAgain': false,
          'canAskAgainBefore': 'true',
          'deniedBefore': 'true',
        },
        MicPermissionStatus.denied,
      ),
      (
        'row9 record but can ask again → denied',
        {
          'granted': false,
          'cancelled': false,
          'canAskAgain': true,
          'canAskAgainBefore': false,
          'deniedBefore': true,
        },
        MicPermissionStatus.denied,
      ),
      // Boundaries beyond the table, derived from DESIGN §2.3.
      (
        'boundary: canAskAgainBefore true alone (deniedBefore missing)',
        {
          'granted': false,
          'cancelled': false,
          'canAskAgain': false,
          'canAskAgainBefore': true,
        },
        MicPermissionStatus.permanentlyDenied,
      ),
      (
        'boundary: deniedBefore true, canAskAgain missing → denied',
        {'granted': false, 'cancelled': false, 'deniedBefore': true},
        MicPermissionStatus.denied,
      ),
      (
        'boundary: both before true, canAskAgain as string → denied',
        {
          'granted': false,
          'cancelled': false,
          'canAskAgain': 'false',
          'canAskAgainBefore': true,
          'deniedBefore': true,
        },
        MicPermissionStatus.denied,
      ),
      (
        'boundary: deniedBefore null, canAskAgainBefore false → denied',
        {
          'granted': false,
          'cancelled': false,
          'canAskAgain': false,
          'canAskAgainBefore': false,
          'deniedBefore': null,
        },
        MicPermissionStatus.denied,
      ),
      (
        'boundary: codec-shaped Map row4 → denied',
        <Object?, Object?>{
          'granted': false,
          'cancelled': false,
          'canAskAgain': false,
          'canAskAgainBefore': false,
          'deniedBefore': false,
        },
        MicPermissionStatus.denied,
      ),
      (
        'boundary: codec-shaped Map row6 → permanentlyDenied',
        <Object?, Object?>{
          'granted': false,
          'cancelled': false,
          'canAskAgain': false,
          'canAskAgainBefore': false,
          'deniedBefore': true,
        },
        MicPermissionStatus.permanentlyDenied,
      ),
    ];

    for (final (name, reply, expected) in rows) {
      test('AC-21 $name → ${expected.name}', () {
        expect(classifyMicPermissionReply(reply), expected);
      });
    }

    // AC-22
    test('AC-22 reply key constants are spelled as the native side sends', () {
      expect(kReplyCanAskAgainBefore, 'canAskAgainBefore');
      expect(kReplyDeniedBefore, 'deniedBefore');
    });

    test('AC-22 row4 built from the constants is denied', () {
      expect(
        classifyMicPermissionReply({
          'granted': false,
          'cancelled': false,
          'canAskAgain': false,
          kReplyCanAskAgainBefore: false,
          kReplyDeniedBefore: false,
        }),
        MicPermissionStatus.denied,
      );
      expect(
        classifyMicPermissionReply({
          'granted': false,
          'cancelled': false,
          'canAskAgain': false,
          kReplyCanAskAgainBefore: false,
          kReplyDeniedBefore: true,
        }),
        MicPermissionStatus.permanentlyDenied,
      );
    });
  });

  group('mic.permission 진단 (before facts)', () {
    late Directory dir;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('mic_permission_cancel');
      installDiagnostics(Diagnostics(directory: dir));
    });

    tearDown(() async {
      resetDiagnostics();
      await dir.delete(recursive: true);
    });

    Future<List<String>> permissionLines() async {
      final all = await diagnostics!.readAll();
      return all
          .split('\n')
          .where((l) => l.contains(' mic.permission '))
          .toList();
    }

    // AC-23
    test('AC-23 뒤로 가기(6절 4행) → denied, 진단에 before 값 둘 다 false', () async {
      final platform = _FakePlatform(reply: row4BackFromNever);
      expect(
        await MicPermissionGate(platform).ensure(),
        MicPermissionStatus.denied,
      );
      expect(platform.requestCalls, 1);

      final lines = await permissionLines();
      expect(lines, hasLength(1));
      expect(lines.single, contains(' result=denied'));
      expect(lines.single, contains(' cancelled=false'));
      expect(lines.single, contains(' canAskAgain=false'));
      expect(lines.single, contains(' canAskAgainBefore=false'));
      expect(lines.single, contains(' deniedBefore=false'));
    });

    test('AC-23 영구 거부(6절 6행) → permanentlyDenied, deniedBefore=true', () async {
      final gate = MicPermissionGate(_FakePlatform(reply: row6FixedThenStart));
      expect(await gate.ensure(), MicPermissionStatus.permanentlyDenied);

      final lines = await permissionLines();
      expect(lines, hasLength(1));
      expect(lines.single, contains(' result=permanentlyDenied'));
      expect(lines.single, contains(' canAskAgainBefore=false'));
      expect(lines.single, contains(' deniedBefore=true'));
    });

    test('AC-23 두 번째 거부(6절 5행) → canAskAgainBefore=true 가 진단에 남는다', () async {
      final gate = MicPermissionGate(
        _FakePlatform(
          reply: {
            'granted': false,
            'cancelled': false,
            'canAskAgain': false,
            'canAskAgainBefore': true,
            'deniedBefore': false,
          },
        ),
      );
      expect(await gate.ensure(), MicPermissionStatus.permanentlyDenied);

      final lines = await permissionLines();
      expect(lines, hasLength(1));
      expect(lines.single, contains(' result=permanentlyDenied'));
      expect(lines.single, contains(' canAskAgainBefore=true'));
      expect(lines.single, contains(' deniedBefore=false'));
    });

    test('AC-23 Map 이 아닌 응답 → before 값 둘 다 <null>', () async {
      final gate = MicPermissionGate(_FakePlatform(reply: 'garbage'));
      expect(await gate.ensure(), MicPermissionStatus.denied);

      final lines = await permissionLines();
      expect(lines, hasLength(1));
      expect(lines.single, contains(' result=denied'));
      expect(lines.single, contains(' canAskAgainBefore=<null>'));
      expect(lines.single, contains(' deniedBefore=<null>'));
    });

    test('AC-23 before 키가 없는 Map → before 값 둘 다 <null>, denied', () async {
      final gate = MicPermissionGate(
        _FakePlatform(
          reply: {'granted': false, 'cancelled': false, 'canAskAgain': false},
        ),
      );
      expect(await gate.ensure(), MicPermissionStatus.denied);

      final lines = await permissionLines();
      expect(lines, hasLength(1));
      expect(lines.single, contains(' result=denied'));
      expect(lines.single, contains(' canAskAgainBefore=<null>'));
      expect(lines.single, contains(' deniedBefore=<null>'));
    });

    test('AC-23 허용이면 before 키가 있어도 mic.permission 0줄', () async {
      final gate = MicPermissionGate(
        _FakePlatform(
          reply: {
            'granted': true,
            'cancelled': false,
            'canAskAgain': false,
            'canAskAgainBefore': true,
            'deniedBefore': true,
          },
        ),
      );
      expect(await gate.ensure(), MicPermissionStatus.granted);
      expect(await permissionLines(), isEmpty);
    });
  });

  group('MethodChannelMicPermissionPlatform (before facts)', () {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

    tearDown(() {
      messenger.setMockMethodCallHandler(_listenChannel, null);
    });

    // AC-24
    for (final (label, reply, expected) in <(String, Object?, MicPermissionStatus)>[
      ('6절 4행 (뒤로 가기)', row4BackFromNever, MicPermissionStatus.denied),
      (
        '6절 6행 (다시 묻지 않기)',
        row6FixedThenStart,
        MicPermissionStatus.permanentlyDenied,
      ),
    ]) {
      test('AC-24 채널 응답 $label → ${expected.name}', () async {
        final methods = <String>[];
        messenger.setMockMethodCallHandler(_listenChannel, (call) async {
          methods.add(call.method);
          return reply;
        });

        final status = await MicPermissionGate(
          const MethodChannelMicPermissionPlatform(),
        ).ensure();

        expect(status, expected);
        expect(methods, ['micPermissionRequest']);
      });
    }
  });
}
