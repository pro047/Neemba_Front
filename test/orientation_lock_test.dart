import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mvp/orientation_lock.dart';

const _method = 'SystemChrome.setPreferredOrientations';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  late List<MethodCall> calls;
  late List<String?> logs;
  late DebugPrintCallback originalDebugPrint;

  setUp(() {
    calls = <MethodCall>[];
    logs = <String?>[];
    originalDebugPrint = debugPrint;
    // logD routes through debugPrint in non-release builds.
    debugPrint = (String? message, {int? wrapWidth}) => logs.add(message);
  });

  tearDown(() {
    debugPrint = originalDebugPrint;
    messenger.setMockMethodCallHandler(SystemChannels.platform, null);
  });

  List<MethodCall> orientationCalls() =>
      calls.where((c) => c.method == _method).toList();

  // AC-7: the exact channel contract, not merely "some SystemChrome call".
  test('AC-7 lockPortrait는 portraitUp 하나만 정확히 1회 보낸다', () async {
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      calls.add(call);
      return null;
    });

    await lockPortrait();

    final sent = orientationCalls();
    expect(sent, hasLength(1));
    expect(sent.single.method, _method);
    expect(sent.single.arguments, <String>['DeviceOrientation.portraitUp']);
    expect(
      logs.where((l) => (l ?? '').contains('orientation lock failed')),
      isEmpty,
      reason: '성공 경로에서는 실패 로그가 없어야 한다',
    );
  });

  // AC-8: a platform failure must not block app start-up.
  test('AC-8 플랫폼이 PlatformException을 던져도 lockPortrait는 정상 완료한다', () async {
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      calls.add(call);
      throw PlatformException(code: 'unavailable', message: 'no orientation');
    });

    await expectLater(lockPortrait(), completes);

    expect(orientationCalls(), hasLength(1), reason: '실패해도 시도는 한 번 했어야 한다');
    expect(
      logs.where((l) => (l ?? '').contains('orientation lock failed')),
      hasLength(1),
      reason: '실패는 logD 로 한 줄 남겨야 한다',
    );
  });

  // AC-8 boundary: "any exception" is swallowed, not only PlatformException.
  test('AC-8 경계: PlatformException이 아닌 예외도 삼키고 로그를 남긴다', () async {
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      calls.add(call);
      throw StateError('channel broke');
    });

    await expectLater(lockPortrait(), completes);

    expect(
      logs.where((l) => (l ?? '').contains('orientation lock failed')),
      hasLength(1),
    );
  });

  // AC-8 boundary: an engine without the platform handler (MissingPlugin).
  test('AC-8 경계: MissingPluginException도 정상 완료한다', () async {
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      calls.add(call);
      throw MissingPluginException('no handler');
    });

    await expectLater(lockPortrait(), completes);

    expect(orientationCalls(), hasLength(1));
  });
}
