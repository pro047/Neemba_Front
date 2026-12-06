import 'dart:async';

import 'package:mvp/link_status.dart';

/// Runs before every test file. The Live blink repeats forever, so any test
/// that reaches Live and calls pumpAndSettle would time out. Blink tests turn
/// it back on themselves (test/link_status_blink_test.dart).
Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  LinkStatusLine.blinkEnabled = false;
  await testMain();
}
