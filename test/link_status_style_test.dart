import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mvp/link_status.dart';

void main() {
  testWidgets('status label is labelSmall at font size 10', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: LinkStatusLine(status: null))),
    );
    final text = tester.widget<Text>(find.byKey(LinkStatusLine.lineKey));
    expect(text.style?.fontSize, 10);
    final labelSmall = Theme.of(
      tester.element(find.byKey(LinkStatusLine.lineKey)),
    ).textTheme.labelSmall!;
    expect(text.style?.fontWeight, labelSmall.fontWeight);
    expect(text.style?.letterSpacing, labelSmall.letterSpacing);
  });
}
