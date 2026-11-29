import 'package:flutter/material.dart';

/// What the status line shows. A null LinkStatus? = no line.
/// starting: Start pressed, first connect not finished yet. Same label as
/// reconnecting, kept apart so firstConnected can tell it from a real reconnect.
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

/// No attempt count, no elapsed time.
String linkStatusLabel(LinkStatus status) {
  switch (status) {
    case LinkStatus.starting:
    case LinkStatus.reconnecting:
      return '재연결 중';
    case LinkStatus.connected:
      return '연결됨';
    case LinkStatus.disconnected:
      return '끊김';
  }
}

/// One line under the language row. null -> nothing drawn.
class LinkStatusLine extends StatelessWidget {
  const LinkStatusLine({super.key, required this.status});

  final LinkStatus? status;

  static const Key lineKey = Key('link-status-line');

  @override
  Widget build(BuildContext context) {
    final current = status;
    if (current == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Text(
        linkStatusLabel(current),
        key: lineKey,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: Theme.of(context).textTheme.bodySmall,
      ),
    );
  }
}
