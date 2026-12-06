import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mvp/link_status.dart';

/// Every value a tab's `_linkStatus` field can hold, including "no line yet".
const List<LinkStatus?> _allCurrents = <LinkStatus?>[
  null,
  LinkStatus.starting,
  LinkStatus.connected,
  LinkStatus.reconnecting,
  LinkStatus.disconnected,
];

/// The text on the status line, or null when there is no line.
String? _lineText(WidgetTester tester) {
  final finder = find.byKey(LinkStatusLine.lineKey);
  if (finder.evaluate().isEmpty) return null;
  final text = tester.widget<Text>(finder);
  return text.data ?? text.textSpan?.toPlainText();
}

void main() {
  group('linkStatusAfter', () {
    // AC-210: the full rule table of the design (§3.2), one assertion per cell.
    test('AC-210 sessionStarted 는 어떤 현재값에서도 starting', () {
      for (final current in _allCurrents) {
        expect(
          linkStatusAfter(current, LinkEvent.sessionStarted),
          LinkStatus.starting,
          reason: 'current=$current',
        );
      }
    });

    test('AC-210 firstConnected 는 starting·null 에서만 connected', () {
      expect(
        linkStatusAfter(LinkStatus.starting, LinkEvent.firstConnected),
        LinkStatus.connected,
      );
      expect(
        linkStatusAfter(null, LinkEvent.firstConnected),
        LinkStatus.connected,
      );
    });

    test('AC-210 firstConnected 는 첫 await 중 도착한 재연결·park 를 덮지 않는다', () {
      expect(
        linkStatusAfter(LinkStatus.reconnecting, LinkEvent.firstConnected),
        LinkStatus.reconnecting,
      );
      expect(
        linkStatusAfter(LinkStatus.disconnected, LinkEvent.firstConnected),
        LinkStatus.disconnected,
      );
      expect(
        linkStatusAfter(LinkStatus.connected, LinkEvent.firstConnected),
        LinkStatus.connected,
      );
    });

    test('AC-210 reconnectAttempt 는 어떤 현재값에서도 reconnecting', () {
      for (final current in _allCurrents) {
        expect(
          linkStatusAfter(current, LinkEvent.reconnectAttempt),
          LinkStatus.reconnecting,
          reason: 'current=$current',
        );
      }
    });

    test('AC-210 reconnected 는 어떤 현재값에서도 connected', () {
      for (final current in _allCurrents) {
        expect(
          linkStatusAfter(current, LinkEvent.reconnected),
          LinkStatus.connected,
          reason: 'current=$current',
        );
      }
    });

    test('AC-210 parked 는 어떤 현재값에서도 disconnected', () {
      for (final current in _allCurrents) {
        expect(
          linkStatusAfter(current, LinkEvent.parked),
          LinkStatus.disconnected,
          reason: 'current=$current',
        );
      }
    });

    test('AC-210 경계: 설계 예시 C·B 의 이벤트 순서를 따라가면 기대한 값을 지난다', () {
      // Example C with an early drop: Start, a reconnect arrives during the
      // first await, then the first await returns.
      var status = linkStatusAfter(null, LinkEvent.sessionStarted);
      status = linkStatusAfter(status, LinkEvent.reconnectAttempt);
      status = linkStatusAfter(status, LinkEvent.firstConnected);
      expect(status, LinkStatus.reconnecting);
      status = linkStatusAfter(status, LinkEvent.reconnected);
      expect(status, LinkStatus.connected);

      // Example B: park, resume (attempt 1), reconnect.
      status = linkStatusAfter(status, LinkEvent.parked);
      expect(status, LinkStatus.disconnected);
      status = linkStatusAfter(status, LinkEvent.reconnectAttempt);
      expect(status, LinkStatus.reconnecting);
      status = linkStatusAfter(status, LinkEvent.reconnected);
      expect(status, LinkStatus.connected);
    });

    test('AC-210 경계: 이전 세션의 connected 위에 새 Start 가 오면 starting 으로 돌아간다', () {
      // A second Start must not inherit the previous session's '연결됨'.
      var status = linkStatusAfter(LinkStatus.connected, LinkEvent.sessionStarted);
      expect(status, LinkStatus.starting);
      status = linkStatusAfter(status, LinkEvent.firstConnected);
      expect(status, LinkStatus.connected);
    });
  });

  // link-status-dot: the AC-211 Korean labels and "null draws nothing" were
  // replaced by the PRD table below (AC-301..AC-305).
  group('linkStatusLabel', () {
    test('AC-301 다섯 경우의 문구가 PRD 표와 같다 (null 은 세션 없음)', () {
      expect(linkStatusLabel(null), 'NOT CONNECTED');
      expect(linkStatusLabel(LinkStatus.starting), 'NOT CONNECTED');
      expect(linkStatusLabel(LinkStatus.connected), 'LIVE');
      expect(linkStatusLabel(LinkStatus.reconnecting), 'RECONNECTING');
      expect(linkStatusLabel(LinkStatus.disconnected), 'CONNECTION ERROR');
    });

    test('AC-301 경계: 세션 없음(null)과 첫 연결 중(starting)만 문구를 공유한다', () {
      final labels = <LinkStatus?, String>{
        for (final status in _allCurrents) status: linkStatusLabel(status),
      };
      expect(labels[null], labels[LinkStatus.starting]);
      // connected, reconnecting, disconnected and "not connected" are distinct.
      expect(
        <String>{
          labels[null]!,
          labels[LinkStatus.connected]!,
          labels[LinkStatus.reconnecting]!,
          labels[LinkStatus.disconnected]!,
        },
        hasLength(4),
      );
    });

    test('AC-305 모든 상태와 null 의 문구에 한글·숫자·"/" 가 없다', () {
      final forbidden = RegExp(r'[가-힣0-9/]');
      for (final status in _allCurrents) {
        final label = linkStatusLabel(status);
        expect(label, isNotEmpty, reason: '$status');
        expect(forbidden.hasMatch(label), isFalse, reason: '$status → "$label"');
      }
    });
  });

  group('linkStatusDotColor', () {
    test('AC-302 다섯 경우의 색이 grey·grey·green·amber·red 다', () {
      const expected = <LinkStatus?, Color>{
        null: Colors.grey,
        LinkStatus.starting: Colors.grey,
        LinkStatus.connected: Colors.green,
        LinkStatus.reconnecting: Colors.amber,
        LinkStatus.disconnected: Colors.red,
      };
      for (final entry in expected.entries) {
        expect(
          linkStatusDotColor(entry.key).toARGB32(),
          entry.value.toARGB32(),
          reason: '${entry.key}',
        );
      }
    });

    test('AC-302 경계: reconnecting 은 yellow 가 아니라 amber 다', () {
      expect(
        linkStatusDotColor(LinkStatus.reconnecting).toARGB32(),
        isNot(Colors.yellow.toARGB32()),
      );
    });
  });

  group('LinkStatusLine', () {
    Future<void> pumpLine(WidgetTester tester, LinkStatus? status) {
      return tester.pumpWidget(
        MaterialApp(home: Scaffold(body: LinkStatusLine(status: status))),
      );
    }

    BoxDecoration dotDecoration(WidgetTester tester) {
      return tester
              .widget<Container>(find.byKey(LinkStatusLine.dotKey))
              .decoration
          as BoxDecoration;
    }

    const expectedLabel = <LinkStatus?, String>{
      null: 'NOT CONNECTED',
      LinkStatus.starting: 'NOT CONNECTED',
      LinkStatus.connected: 'LIVE',
      LinkStatus.reconnecting: 'RECONNECTING',
      LinkStatus.disconnected: 'CONNECTION ERROR',
    };
    const expectedColor = <LinkStatus?, Color>{
      null: Colors.grey,
      LinkStatus.starting: Colors.grey,
      LinkStatus.connected: Colors.green,
      LinkStatus.reconnecting: Colors.amber,
      LinkStatus.disconnected: Colors.red,
    };

    testWidgets('AC-303 다섯 경우 모두 원형 동그라미 + 문구 한 줄 (null 포함)', (tester) async {
      for (final status in _allCurrents) {
        await pumpLine(tester, status);
        final reason = 'status=$status';

        expect(find.byKey(LinkStatusLine.lineKey), findsOneWidget, reason: reason);
        expect(find.byKey(LinkStatusLine.dotKey), findsOneWidget, reason: reason);
        expect(_lineText(tester), expectedLabel[status], reason: reason);

        final decoration = dotDecoration(tester);
        expect(
          decoration.color?.toARGB32(),
          expectedColor[status]!.toARGB32(),
          reason: reason,
        );
        expect(decoration.shape, BoxShape.circle, reason: reason);

        final dot = tester.getRect(find.byKey(LinkStatusLine.dotKey));
        final text = tester.getRect(find.byKey(LinkStatusLine.lineKey));
        expect(dot.width, greaterThan(0), reason: reason);
        expect(dot.height, greaterThan(0), reason: reason);
        expect(dot.right, lessThanOrEqualTo(text.left), reason: '$reason: 동그라미가 왼쪽');
        expect(dot.center.dy, greaterThanOrEqualTo(text.top), reason: '$reason: 같은 줄');
        expect(dot.center.dy, lessThanOrEqualTo(text.bottom), reason: '$reason: 같은 줄');

        // The label is the only text the line draws.
        expect(
          find.descendant(
            of: find.byType(LinkStatusLine),
            matching: find.byType(Text),
          ),
          findsOneWidget,
          reason: reason,
        );
      }
    });

    testWidgets('AC-303 경계: 좁은 폭에서도 넘침 없이 한 줄로 그린다', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: 60,
                child: LinkStatusLine(status: LinkStatus.disconnected),
              ),
            ),
          ),
        ),
      );

      expect(tester.takeException(), isNull);
      expect(find.byKey(LinkStatusLine.dotKey), findsOneWidget);
      final text = tester.widget<Text>(find.byKey(LinkStatusLine.lineKey));
      expect(text.maxLines, 1);
      expect(text.overflow, TextOverflow.ellipsis);
    });

    testWidgets('AC-304 같은 위젯을 reconnecting → connected → null 로 다시 그리면 문구·색이 함께 바뀐다', (
      tester,
    ) async {
      await pumpLine(tester, LinkStatus.reconnecting);
      expect(find.byKey(LinkStatusLine.lineKey), findsOneWidget);
      expect(find.byKey(LinkStatusLine.dotKey), findsOneWidget);
      expect(_lineText(tester), 'RECONNECTING');
      expect(dotDecoration(tester).color?.toARGB32(), Colors.amber.toARGB32());

      await pumpLine(tester, LinkStatus.connected);
      expect(find.byKey(LinkStatusLine.lineKey), findsOneWidget);
      expect(find.byKey(LinkStatusLine.dotKey), findsOneWidget);
      expect(_lineText(tester), 'LIVE');
      expect(dotDecoration(tester).color?.toARGB32(), Colors.green.toARGB32());
      expect(find.text('RECONNECTING'), findsNothing);

      await pumpLine(tester, null);
      expect(find.byKey(LinkStatusLine.lineKey), findsOneWidget);
      expect(find.byKey(LinkStatusLine.dotKey), findsOneWidget);
      expect(_lineText(tester), 'NOT CONNECTED');
      expect(dotDecoration(tester).color?.toARGB32(), Colors.grey.toARGB32());
      expect(find.text('LIVE'), findsNothing);
    });
  });
}
