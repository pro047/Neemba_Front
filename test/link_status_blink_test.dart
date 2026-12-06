import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mvp/link_status.dart';

void main() {
  // flutter_test_config.dart turns the blink off for every other test.
  setUp(() => LinkStatusLine.blinkEnabled = true);
  tearDown(() => LinkStatusLine.blinkEnabled = false);

  Widget line(LinkStatus? status, {bool disableAnimations = false}) {
    return MaterialApp(
      home: MediaQuery(
        data: MediaQueryData(disableAnimations: disableAnimations),
        child: Scaffold(body: LinkStatusLine(status: status)),
      ),
    );
  }

  double dotOpacity(WidgetTester tester) {
    return tester
        .widget<FadeTransition>(
          find
              .ancestor(
                of: find.byKey(LinkStatusLine.dotKey),
                matching: find.byType(FadeTransition),
              )
              .first, // MaterialApp's route transitions fade too; nearest wins.
        )
        .opacity
        .value;
  }

  testWidgets('Live: the dot fades out and back in, repeatedly', (
    tester,
  ) async {
    await tester.pumpWidget(line(LinkStatus.connected));
    expect(dotOpacity(tester), 1.0);

    await tester.pump(LinkStatusLine.blinkHalfPeriod);
    expect(dotOpacity(tester), closeTo(0.2, 0.01));

    await tester.pump(LinkStatusLine.blinkHalfPeriod);
    expect(dotOpacity(tester), closeTo(1.0, 0.01));

    // Still going: another frame is always scheduled.
    await tester.pump(LinkStatusLine.blinkHalfPeriod ~/ 2);
    expect(dotOpacity(tester), lessThan(1.0));
    expect(tester.binding.hasScheduledFrame, isTrue);
  });

  for (final status in <LinkStatus?>[
    null,
    LinkStatus.starting,
    LinkStatus.reconnecting,
    LinkStatus.disconnected,
  ]) {
    testWidgets('$status: the dot stays solid and nothing animates', (
      tester,
    ) async {
      await tester.pumpWidget(line(status));
      await tester.pump(LinkStatusLine.blinkHalfPeriod ~/ 2);
      expect(dotOpacity(tester), 1.0);
      expect(tester.binding.hasScheduledFrame, isFalse);
    });
  }

  testWidgets('leaving Live mid-fade restores a solid dot and stops', (
    tester,
  ) async {
    await tester.pumpWidget(line(LinkStatus.connected));
    await tester.pump(LinkStatusLine.blinkHalfPeriod ~/ 2);
    expect(dotOpacity(tester), lessThan(1.0));

    await tester.pumpWidget(line(LinkStatus.reconnecting));
    expect(dotOpacity(tester), 1.0);
    await tester.pump(LinkStatusLine.blinkHalfPeriod);
    expect(dotOpacity(tester), 1.0);
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  testWidgets('back to Live starts blinking again', (tester) async {
    await tester.pumpWidget(line(LinkStatus.reconnecting));
    await tester.pumpWidget(line(LinkStatus.connected));
    await tester.pump(LinkStatusLine.blinkHalfPeriod ~/ 2);
    expect(dotOpacity(tester), lessThan(1.0));
  });

  testWidgets('OS "remove animations" on: Live dot stays solid', (
    tester,
  ) async {
    await tester.pumpWidget(
      line(LinkStatus.connected, disableAnimations: true),
    );
    await tester.pump(LinkStatusLine.blinkHalfPeriod ~/ 2);
    expect(dotOpacity(tester), 1.0);
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  testWidgets('blinkEnabled off: Live dot stays solid', (tester) async {
    LinkStatusLine.blinkEnabled = false;
    await tester.pumpWidget(line(LinkStatus.connected));
    await tester.pump(LinkStatusLine.blinkHalfPeriod ~/ 2);
    expect(dotOpacity(tester), 1.0);
  });
}
