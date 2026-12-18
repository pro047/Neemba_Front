import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mvp/diagnostics.dart';
import 'package:mvp/mic_permission.dart';

/// Replies with whatever the test sets. [toThrow] wins over [reply].
class _FakePlatform implements MicPermissionPlatform {
  _FakePlatform({this.reply, this.toThrow});

  Object? reply;
  Object? toThrow;

  @override
  Future<Object?> requestMicPermission() async {
    final error = toThrow;
    if (error != null) throw error;
    return reply;
  }

  @override
  Future<void> openAppSettings() async {}
}

const MethodChannel _listenChannel = MethodChannel(
  'app.neemba.translation/listen_service',
);

// DESIGN §4.4 key order (fixed).
const List<String> _diagKeys = [
  'startup',
  'startupRequestedAt',
  'startupAskedMic',
  'startupResultAt',
  'startupResultCount',
  'startupHasMic',
  'startupGranted',
  'startupRationale',
  'startupWroteDenied',
];

const Map<String, Object?> _allNull = {
  'startup': null,
  'startupRequestedAt': null,
  'startupAskedMic': null,
  'startupResultAt': null,
  'startupResultCount': null,
  'startupHasMic': null,
  'startupGranted': null,
  'startupRationale': null,
  'startupWroteDenied': null,
};

// All 8 startup facts as Kotlin sends them (DESIGN §4.3).
const Map<String, Object?> _startupFacts = {
  'startupRequestedAt': 1766102400123,
  'startupAskedMic': true,
  'startupResultAt': 1766102405000,
  'startupResultCount': 2,
  'startupHasMic': true,
  'startupGranted': false,
  'startupRationale': false,
  'startupWroteDenied': false,
};

const Map<String, Object?> _startupFactsDiag = {
  'startup': 'result',
  'startupRequestedAt': '2025-12-19T00:00:00.123Z',
  'startupAskedMic': true,
  'startupResultAt': '2025-12-19T00:00:05.000Z',
  'startupResultCount': 2,
  'startupHasMic': true,
  'startupGranted': false,
  'startupRationale': false,
  'startupWroteDenied': false,
};

// Same rows as test/mic_permission_test.dart (mic-permission-cancel §6).
const Map<String, Object?> _row4BackFromNever = {
  'granted': false,
  'cancelled': false,
  'canAskAgain': false,
  'canAskAgainBefore': false,
  'deniedBefore': false,
};
const Map<String, Object?> _row6FixedThenStart = {
  'granted': false,
  'cancelled': false,
  'canAskAgain': false,
  'canAskAgainBefore': false,
  'deniedBefore': true,
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // AC-1
  test('AC-1 응답 키 상수 8개의 철자가 Kotlin 키와 같다', () {
    expect(kReplyStartupRequestedAt, 'startupRequestedAt');
    expect(kReplyStartupAskedMic, 'startupAskedMic');
    expect(kReplyStartupResultAt, 'startupResultAt');
    expect(kReplyStartupResultCount, 'startupResultCount');
    expect(kReplyStartupHasMic, 'startupHasMic');
    expect(kReplyStartupGranted, 'startupGranted');
    expect(kReplyStartupRationale, 'startupRationale');
    expect(kReplyStartupWroteDenied, 'startupWroteDenied');
  });

  group('AC-2 micStartupDiagFields', () {
    void expectFields(Object? reply, Map<String, Object?> expected) {
      final fields = micStartupDiagFields(reply);
      expect(fields, equals(expected));
      expect(fields.keys.toList(), _diagKeys);
    }

    // AC-2
    for (final (name, reply) in <(String, Object?)>[
      ('null', null),
      ('String', 'garbage'),
      ('List', [1]),
    ]) {
      test('AC-2 Map 아님($name) → 9키 전부 null, 키 순서 고정', () {
        expectFields(reply, _allNull);
      });
    }

    test('AC-2 빈 Map → startup=none, 나머지 null', () {
      expectFields(<String, Object?>{}, {..._allNull, 'startup': 'none'});
    });

    test('AC-2 요청 사실만 → startup=noResult, 요청 시각 ISO', () {
      expectFields(
        {'startupRequestedAt': 1766102400123, 'startupAskedMic': true},
        {
          ..._allNull,
          'startup': 'noResult',
          'startupRequestedAt': '2025-12-19T00:00:00.123Z',
          'startupAskedMic': true,
        },
      );
    });

    test('AC-2 8키 모두 → startup=result, 각 값(시각은 ISO)', () {
      expectFields(_startupFacts, _startupFactsDiag);
    });

    test('AC-2 결과 시각만 있고 요청 시각 없음 → startup=result, requestedAt null', () {
      expectFields(
        {'startupResultAt': 1766102405000},
        {
          ..._allNull,
          'startup': 'result',
          'startupResultAt': '2025-12-19T00:00:05.000Z',
        },
      );
    });

    test('AC-2 타입 불일치(문자열) → 해당 값 null, requestedAt 문자열뿐이면 none', () {
      expectFields(
        {
          'startupRequestedAt': '1766102400123',
          'startupResultCount': '2',
          'startupGranted': 'true',
        },
        {..._allNull, 'startup': 'none'},
      );
    });

    test('AC-2 범위 밖 int requestedAt → 던지지 않고 null, startup=noResult', () {
      expectFields(
        {'startupRequestedAt': 9000000000000000},
        {..._allNull, 'startup': 'noResult'},
      );
    });

    test('AC-2 codec 모양 Map<Object?, Object?> 도 같은 결과', () {
      expectFields(
        Map<Object?, Object?>.from(_startupFacts),
        _startupFactsDiag,
      );
    });

    // Boundaries beyond the listed rows.
    test('AC-2 경계: 결과 시각이 문자열이고 요청 시각 int → startup=noResult', () {
      expectFields(
        {
          'startupRequestedAt': 1766102400123,
          'startupResultAt': '1766102405000',
        },
        {
          ..._allNull,
          'startup': 'noResult',
          'startupRequestedAt': '2025-12-19T00:00:00.123Z',
        },
      );
    });

    test('AC-2 경계: 범위 밖 int resultAt → resultAt null 이지만 startup=result', () {
      expectFields(
        {'startupResultAt': 9000000000000000},
        {..._allNull, 'startup': 'result'},
      );
    });

    test('AC-2 경계: 시각이 double → null, startup=none', () {
      expectFields(
        {'startupRequestedAt': 1766102400123.0, 'startupResultCount': 2.0},
        {..._allNull, 'startup': 'none'},
      );
    });

    test('AC-2 경계: 값이 명시적 null 인 8키 → startup=none, 전부 null', () {
      expectFields(
        {for (final k in _startupFacts.keys) k: null},
        {..._allNull, 'startup': 'none'},
      );
    });

    test('AC-2 경계: 빈 결과(count=0, hasMic=false) 는 0·false 그대로 (후보 B)', () {
      expectFields(
        {
          'startupRequestedAt': 1766102400123,
          'startupAskedMic': true,
          'startupResultAt': 1766102405000,
          'startupResultCount': 0,
          'startupHasMic': false,
          'startupGranted': false,
          'startupRationale': false,
          'startupWroteDenied': false,
        },
        {
          ..._startupFactsDiag,
          'startupResultCount': 0,
          'startupHasMic': false,
        },
      );
    });

    test('AC-2 경계: 불리언 자리의 숫자·문자열 → null (true 만 통과하지 않는다)', () {
      expectFields(
        {
          'startupAskedMic': 1,
          'startupHasMic': 'false',
          'startupGranted': true,
          'startupRationale': 0,
          'startupWroteDenied': true,
        },
        {
          ..._allNull,
          'startup': 'none',
          'startupGranted': true,
          'startupWroteDenied': true,
        },
      );
    });

    test('AC-2 경계: 기존 5키가 섞여 있어도 startup 필드에 새지 않는다', () {
      expectFields(
        {..._row6FixedThenStart, ..._startupFacts},
        _startupFactsDiag,
      );
    });
  });

  // AC-8
  group('AC-8 분류 불변', () {
    const extra = {
      'startupWroteDenied': true,
      'startupRationale': true,
      'startupResultAt': 1,
    };

    test('AC-8 row4 + startup 키 → denied', () {
      expect(
        classifyMicPermissionReply({..._row4BackFromNever, ...extra}),
        MicPermissionStatus.denied,
      );
    });

    test('AC-8 row6 + startup 키 → permanentlyDenied', () {
      expect(
        classifyMicPermissionReply({..._row6FixedThenStart, ...extra}),
        MicPermissionStatus.permanentlyDenied,
      );
    });

    test('AC-8 granted + 8키 → granted', () {
      expect(
        classifyMicPermissionReply({'granted': true, ..._startupFacts}),
        MicPermissionStatus.granted,
      );
    });
  });

  group('mic.permission 진단 (startup facts)', () {
    late Directory dir;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('mic_startup_diag');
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

    // AC-3
    test('AC-3 denied + 8키 → 1줄에 startup 사실과 기존 필드', () async {
      final gate = MicPermissionGate(
        _FakePlatform(
          reply: {
            'granted': false,
            'cancelled': false,
            'canAskAgain': true,
            'canAskAgainBefore': false,
            'deniedBefore': false,
            ..._startupFacts,
          },
        ),
      );
      expect(await gate.ensure(), MicPermissionStatus.denied);

      final lines = await permissionLines();
      expect(lines, hasLength(1));
      final line = lines.single;
      expect(line, contains(' result=denied'));
      expect(line, contains(' deniedBefore=false'));
      expect(line, contains(' startup=result'));
      expect(line, contains(' startupRequestedAt=2025-12-19T00:00:00.123Z'));
      expect(line, contains(' startupAskedMic=true'));
      expect(line, contains(' startupResultAt=2025-12-19T00:00:05.000Z'));
      expect(line, contains(' startupResultCount=2'));
      expect(line, contains(' startupHasMic=true'));
      expect(line, contains(' startupGranted=false'));
      expect(line, contains(' startupRationale=false'));
      expect(line, contains(' startupWroteDenied=false'));
    });

    // AC-4
    test('AC-4 denied + 요청 시각만 → startup=noResult, resultAt=<null>', () async {
      final gate = MicPermissionGate(
        _FakePlatform(
          reply: {
            ..._row4BackFromNever,
            'startupRequestedAt': 1766102400123,
            'startupAskedMic': true,
          },
        ),
      );
      expect(await gate.ensure(), MicPermissionStatus.denied);

      final lines = await permissionLines();
      expect(lines, hasLength(1));
      expect(lines.single, contains(' startup=noResult'));
      expect(lines.single, contains(' startupResultAt=<null>'));
      expect(lines.single, contains(' startupWroteDenied=<null>'));
    });

    // AC-5
    test('AC-5 startup 키 없음 → startup=none, 기존 필드가 앞', () async {
      final gate = MicPermissionGate(_FakePlatform(reply: _row4BackFromNever));
      expect(await gate.ensure(), MicPermissionStatus.denied);

      final lines = await permissionLines();
      expect(lines, hasLength(1));
      final line = lines.single;
      expect(line, contains(' startup=none'));
      final resultAt = line.indexOf(' result=');
      final deniedBeforeAt = line.indexOf(' deniedBefore=');
      final startupAt = line.indexOf(' startup=');
      expect(resultAt, greaterThanOrEqualTo(0));
      expect(startupAt, greaterThan(resultAt));
      expect(startupAt, greaterThan(deniedBeforeAt));
    });

    // AC-6
    test('AC-6 플랫폼이 던짐 → startup=<null>, result=denied', () async {
      final gate = MicPermissionGate(
        _FakePlatform(toThrow: PlatformException(code: 'boom')),
      );
      expect(await gate.ensure(), MicPermissionStatus.denied);

      final lines = await permissionLines();
      expect(lines, hasLength(1));
      expect(lines.single, contains(' result=denied'));
      expect(lines.single, contains(' startup=<null>'));
      expect(lines.single, contains(' startupRequestedAt=<null>'));
    });

    test('AC-6 Map 아닌 응답 → startup=<null>, result=denied', () async {
      final gate = MicPermissionGate(_FakePlatform(reply: 'garbage'));
      expect(await gate.ensure(), MicPermissionStatus.denied);

      final lines = await permissionLines();
      expect(lines, hasLength(1));
      expect(lines.single, contains(' result=denied'));
      expect(lines.single, contains(' startup=<null>'));
    });

    // AC-7
    test('AC-7 granted + 8키 → mic.permission 0줄', () async {
      final gate = MicPermissionGate(
        _FakePlatform(reply: {'granted': true, ..._startupFacts}),
      );
      expect(await gate.ensure(), MicPermissionStatus.granted);

      expect(await permissionLines(), isEmpty);
    });

    group('AC-9 채널 경유', () {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

      tearDown(() {
        messenger.setMockMethodCallHandler(_listenChannel, null);
      });

      // AC-9
      test('AC-9 row6 + 8키(int64 시각) → permanentlyDenied, ISO 시각 기록', () async {
        messenger.setMockMethodCallHandler(_listenChannel, (call) async {
          return {..._row6FixedThenStart, ..._startupFacts};
        });

        final status = await MicPermissionGate(
          const MethodChannelMicPermissionPlatform(),
        ).ensure();

        expect(status, MicPermissionStatus.permanentlyDenied);
        final lines = await permissionLines();
        expect(lines, hasLength(1));
        expect(lines.single, contains(' result=permanentlyDenied'));
        expect(
          lines.single,
          contains(' startupRequestedAt=2025-12-19T00:00:00.123Z'),
        );
        expect(lines.single, contains(' startup=result'));
      });
    });
  });
}
