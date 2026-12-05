import 'package:flutter/material.dart';

/// What the status line shows. A null LinkStatus? = no session.
/// starting: Start pressed, first connect not finished yet. Looks like no
/// session, kept apart so firstConnected can tell it from a real reconnect.
enum LinkStatus { starting, connected, reconnecting, disconnected }

enum LinkEvent {
  sessionStarted,
  firstConnected,
  reconnectAttempt,
  reconnected,
  parked,
}

/// Pure transition function for the status line.
LinkStatus? linkStatusAfter(LinkStatus? current, LinkEvent event) {
  switch (event) {
    case LinkEvent.sessionStarted:
      return LinkStatus.starting;
    case LinkEvent.firstConnected:
      // A reconnect/park that arrived during the first await is not overwritten.
      if (current == null || current == LinkStatus.starting) {
        return LinkStatus.connected;
      }
      return current;
    case LinkEvent.reconnectAttempt:
      return LinkStatus.reconnecting;
    case LinkEvent.reconnected:
      return LinkStatus.connected;
    case LinkEvent.parked:
      return LinkStatus.disconnected;
  }
}

/// No attempt count, no elapsed time. null = no session.
String linkStatusLabel(LinkStatus? status) {
  switch (status) {
    case null:
    case LinkStatus.starting:
      return 'Not connected';
    case LinkStatus.connected:
      return 'Live';
    case LinkStatus.reconnecting:
      return 'Reconnecting';
    case LinkStatus.disconnected:
      return 'Connection error';
  }
}

Color linkStatusDotColor(LinkStatus? status) {
  switch (status) {
    case null:
    case LinkStatus.starting:
      return Colors.grey;
    case LinkStatus.connected:
      return Colors.green;
    case LinkStatus.reconnecting:
      return Colors.amber;
    case LinkStatus.disconnected:
      return Colors.red;
  }
}

/// One line under the language row: colored dot, then the label.
class LinkStatusLine extends StatelessWidget {
  const LinkStatusLine({super.key, required this.status});

  final LinkStatus? status;

  static const Key lineKey = Key('link-status-line');
  static const Key dotKey = Key('link-status-dot');

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            key: dotKey,
            width: 10,
            height: 10,
            decoration: BoxDecoration(
              color: linkStatusDotColor(status),
              shape: BoxShape.circle,
            ),
          ),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              linkStatusLabel(status),
              key: lineKey,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
        ],
      ),
    );
  }
}
