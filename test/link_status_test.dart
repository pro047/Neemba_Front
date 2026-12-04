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

  group('linkStatusLabel', () {
    test('AC-211 문구는 사람 답으로 확정된 세 가지다', () {
      expect(linkStatusLabel(LinkStatus.starting), '재연결 중');
      expect(linkStatusLabel(LinkStatus.reconnecting), '재연결 중');
      expect(linkStatusLabel(LinkStatus.connected), '연결됨');
      expect(linkStatusLabel(LinkStatus.disconnected), '끊김');
    });

    test('AC-211 어떤 상태의 문구에도 숫자·"/" 가 없다 (횟수·n/12 미표시)', () {
      final forbidden = RegExp(r'[0-9/]');
      for (final status in LinkStatus.values) {
        final label = linkStatusLabel(status);
        expect(label, isNotEmpty, reason: '$status');
        expect(forbidden.hasMatch(label), isFalse, reason: '$status → "$label"');
      }
    });
  });

  group('LinkStatusLine', () {
    Future<void> pumpLine(WidgetTester tester, LinkStatus? status) {
      return tester.pumpWidget(
        MaterialApp(home: Scaffold(body: LinkStatusLine(status: status))),
      );
    }

    testWidgets('AC-211 null 이면 줄이 없다', (tester) async {
      await pumpLine(tester, null);

      expect(find.byKey(LinkStatusLine.lineKey), findsNothing);
      expect(
        find.descendant(
          of: find.byType(LinkStatusLine),
          matching: find.byType(Text),
        ),
        findsNothing,
      );
    });

    testWidgets('AC-211 각 상태의 문구를 lineKey 가 달린 한 줄로 그린다', (tester) async {
      const expected = <LinkStatus, String>{
        LinkStatus.starting: '재연결 중',
        LinkStatus.reconnecting: '재연결 중',
        LinkStatus.connected: '연결됨',
        LinkStatus.disconnected: '끊김',
      };
      for (final entry in expected.entries) {
        await pumpLine(tester, entry.key);
        expect(find.byKey(LinkStatusLine.lineKey), findsOneWidget, reason: '${entry.key}');
        expect(_lineText(tester), entry.value, reason: '${entry.key}');
      }
    });

    testWidgets('AC-211 경계: 상태가 바뀌면 같은 줄이 새 문구로 바뀐다', (tester) async {
      await pumpLine(tester, LinkStatus.reconnecting);
      expect(_lineText(tester), '재연결 중');

      await pumpLine(tester, LinkStatus.connected);
      expect(_lineText(tester), '연결됨');
      expect(find.text('재연결 중'), findsNothing);

      await pumpLine(tester, null);
      expect(_lineText(tester), isNull);
    });
  });
}
