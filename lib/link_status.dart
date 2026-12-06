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
      return 'NOT CONNECTED';
    case LinkStatus.connected:
      return 'LIVE';
    case LinkStatus.reconnecting:
      return 'RECONNECTING';
    case LinkStatus.disconnected:
      return 'CONNECTION ERROR';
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
/// The dot fades in and out while Live.
class LinkStatusLine extends StatefulWidget {
  const LinkStatusLine({super.key, required this.status});

  final LinkStatus? status;

  static const Key lineKey = Key('link-status-line');
  static const Key dotKey = Key('link-status-dot');

  /// One fade-out (or fade-in) of the Live blink.
  static const Duration blinkHalfPeriod = Duration(milliseconds: 800);

  /// Off for tests by default (test/flutter_test_config.dart): a repeating
  /// animation keeps scheduling frames, so pumpAndSettle never returns.
  @visibleForTesting
  static bool blinkEnabled = true;

  @override
  State<LinkStatusLine> createState() => _LinkStatusLineState();
}

class _LinkStatusLineState extends State<LinkStatusLine>
    with SingleTickerProviderStateMixin {
  late final AnimationController _blink = AnimationController(
    vsync: this,
    duration: LinkStatusLine.blinkHalfPeriod,
  );
  late final Animation<double> _opacity = Tween<double>(
    begin: 1.0,
    end: 0.2,
  ).animate(CurvedAnimation(parent: _blink, curve: Curves.easeInOut));

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncBlink();
  }

  @override
  void didUpdateWidget(LinkStatusLine oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncBlink();
  }

  void _syncBlink() {
    final shouldBlink =
        LinkStatusLine.blinkEnabled &&
        widget.status == LinkStatus.connected &&
        !(MediaQuery.maybeDisableAnimationsOf(context) ?? false);
    if (shouldBlink) {
      if (!_blink.isAnimating) {
        _blink.repeat(reverse: true);
      }
    } else if (_blink.isAnimating || _blink.value != 0) {
      _blink.stop();
      _blink.value = 0;
    }
  }

  @override
  void dispose() {
    _blink.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        FadeTransition(
          opacity: _opacity,
          child: Container(
            key: LinkStatusLine.dotKey,
            width: 10,
            height: 10,
            decoration: BoxDecoration(
              color: linkStatusDotColor(widget.status),
              shape: BoxShape.circle,
            ),
          ),
        ),
        const SizedBox(width: 8),
        Flexible(
          child: Text(
            linkStatusLabel(widget.status),
            key: LinkStatusLine.lineKey,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(
              context,
            ).textTheme.labelSmall?.copyWith(fontSize: 10),
          ),
        ),
      ],
    );
  }
}
