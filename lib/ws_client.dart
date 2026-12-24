import 'dart:convert';
import 'dart:async';

import 'package:web_socket_channel/io.dart';
import 'package:mvp/diagnostics.dart';
import 'package:mvp/log.dart';

/// ws 재시도 예산.
///
/// 이전 주석은 "서버가 끊김 후 300초 동안 pending 큐를 유지한다"를 근거로 12회를
/// 잡았으나, 그 백로그는 멀티 청취자 작업(D3/P1)에서 제거됐다(서버 확인,
/// 2026-08-17). 지금 서버에는 다운링크 유지 창도 시간 기반 만료도 없고, 세션은
/// POST /internal/sessions/stop 으로만 끝난다. 따라서 "창 안에 복귀"라는 목표는
/// 존재하지 않으며, 재시도 횟수는 순수하게 "사용자를 얼마나 기다리게 할 것인가"다.
///
/// 진짜 종료 신호는 close code다 — [kWsSessionNotFound] 참조.
const Duration kWsMaxBackoff = Duration(seconds: 30);

/// MIC 세션은 업링크가 수명을 지배한다. 업링크가 서버 유예(10초)를 넘겨 끊기면
/// 세션이 통째로 사라지므로, 다운링크를 몇 분씩 붙잡아봐야 살릴 세션이 없다.
/// 1·2·4·8·16·30 = 61초면 순수 다운링크 순단을 덮기에 충분하다.
const int kWsMaxRetriesMic = 6;

/// maxRetries value for a session the app must never end on its own
/// (URL/RTMP: no uplink the app keeps, so the session does not die by itself).
/// Only stop/close or close code 4404/4410 ends it.
const int? kWsRetryUnlimited = null;

/// 라이브가 아닌 세션에 붙었을 때 서버가 보내는 close code
/// (`CLOSE_SESSION_NOT_FOUND`, services/python websocket.py). 이걸 받으면
/// 세션이 이미 끝난 것이므로 재시도는 무의미하다.
///
/// 주의: 1000(정상 종료)은 종료 신호가 아니다. 세션이 살아 있어도 서버가
/// keepalive 로 떨어뜨린 소켓은 1000으로 닫으므로, 1000을 받으면 재접속해야 한다.
const int kWsSessionNotFound = 4404;

/// Sent on every live socket when the server ends the session
/// (`CLOSE_SESSION_ENDED`, services/python websocket.py). Same contract as
/// [kWsSessionNotFound]: do not retry.
const int kWsSessionEnded = 4410;

/// Passed to onPermanentFailure when the server said the session is over
/// ([kWsSessionNotFound] or [kWsSessionEnded]), as opposed to the retry budget
/// running out.
class WsSessionOver implements Exception {
  const WsSessionOver(this.closeCode);
  final int closeCode;

  @override
  String toString() => 'WsSessionOver: $closeCode';
}

/// A black-holed TCP connect never completes on its own, so the handshake gets
/// its own deadline; without it a single attempt can hang the whole retry loop.
const Duration kWsConnectTimeout = Duration(seconds: 10);

/// Teardown deadline. Local cleanup must never wait on a socket longer than a
/// user is willing to hold a dead Stop button.
const Duration kWsCloseTimeout = Duration(seconds: 3);

/// Client-initiated ping interval. Without it a silently dead TCP link (no FIN,
/// no RST — a NAT drop or a radio handover) leaves the stream open forever: no
/// onDone, no onError, so the retry loop never starts. dart:io closes the
/// socket with 1001 when a ping goes unanswered for one more interval, which
/// lands in the ordinary onDone reconnect path, so a dead link is noticed
/// within ~2x this value.
///
/// Not tied to the server's application ping ({"type":"ping"} every 30s):
/// waiting on that would need a silence threshold well past 30s to avoid
/// false alarms. Protocol pongs come from the server's websockets library and
/// pass through nginx untouched.
const Duration kWsPingInterval = Duration(seconds: 15);

/// Backoff for the [attempt]-th retry (1-based): min(initial * 2^(attempt-1),
/// max). For 0 < initial <= max the result is always in [initial, max]: it
/// never goes negative (Future.delayed would fire at once) or above max.
Duration wsRetryBackoff(
  int attempt, {
  required Duration initial,
  required Duration max,
}) {
  // Double step by step and stop once the cap is reached, so the value never
  // grows past 2 * max and cannot wrap int64 (a single shift did, for
  // attempts 55..62).
  final maxMillis = max.inMilliseconds;
  var millis = initial.inMilliseconds;
  for (var i = 1; i < attempt && millis < maxMillis; i++) {
    millis *= 2;
  }
  return Duration(milliseconds: millis > maxMillis ? maxMillis : millis);
}

/// Whether another reconnect may be scheduled. [currentRetry] counts the
/// retries already made, so the total attempt count is exactly [maxRetries].
/// A null [maxRetries] means no budget: always true.
bool wsShouldRetry(int currentRetry, int? maxRetries) =>
    maxRetries == null || currentRetry < maxRetries;

/// Adds the device's install id as `clientId` so the server can tell a
/// reconnect from the same device apart from a new listener, and join its
/// ws_blips rows to the diagnostics uploads that carry the same id. Without it
/// the server mints a fresh uuid4 per connection. Other query parameters
/// (sessionId) are kept as the backend sent them.
Uri wsWithClientId(Uri uri, String? clientId) {
  if (clientId == null || clientId.isEmpty) return uri;
  return uri.replace(
    queryParameters: {...uri.queryParameters, 'clientId': clientId},
  );
}

/// Sets the `lang` query on the downlink URL the server handed out, so the
/// server translates this listener's subtitles into [lang]. Other query
/// parameters (sessionId) are kept; an existing `lang` is replaced.
String wsUrlWithLang(String webSocketUrl, String lang) {
  final uri = Uri.parse(webSocketUrl);
  return uri
      .replace(queryParameters: {...uri.queryParameters, 'lang': lang})
      .toString();
}

String? _installedClientId() => diagnostics?.state?.installId;

class WsClient {
  final Map<String, dynamic> _headers;
  final String? _baseHttpUrl;
  IOWebSocketChannel? _channel;
  StreamSubscription? _subscription;
  final Duration _pingInterval;
  final String? Function() _clientId;
  bool _shouldReconnect = false;
  int _currentRetry = 0;

  /// Bumped by every [connectWithRetry] and [stopReconnecting]. Each retry
  /// chain remembers the value it started with and stands down once it no
  /// longer matches. [_shouldReconnect] alone cannot do this: a chain asleep
  /// in its backoff sees the flag that the *next* connect turned back on, then
  /// wakes up and discards that connect's channel.
  int _generation = 0;

  bool _foreground = true;
  bool _connected = false;

  /// The retry chain that stopped because the app was not in the foreground.
  /// [resume] re-enters that chain with a fresh budget; [generation] keeps a
  /// chain that was superseded meanwhile from waking up.
  ({int generation, Future<void> Function() resume})? _parked;

  WsClient({
    Map<String, dynamic>? headers,
    String? baseHttpUrl,
    Duration pingInterval = kWsPingInterval,
    String? Function()? clientId,
  })  : _headers = headers ?? const {},
        _baseHttpUrl = baseHttpUrl,
        _pingInterval = pingInterval,
        _clientId = clientId ?? _installedClientId;

  Uri _buildUri(String webSocketUrl) =>
      wsWithClientId(_withBaseHost(Uri.parse(webSocketUrl)), _clientId());

  Uri _withBaseHost(Uri rawUri) {
    if (_baseHttpUrl == null) return rawUri;

    final base = Uri.parse(_baseHttpUrl);
    final scheme = base.scheme == 'https' ? 'wss' : 'ws';
    final port = base.hasPort
        ? base.port
        : scheme == 'wss'
        ? 443
        : 80;

    // Keep path/query from backend response, override host/scheme/port to match REST base.
    return rawUri.replace(scheme: scheme, host: base.host, port: port);
  }

  /// Stops the retry loop without touching the socket. Callers that are about
  /// to tear down local resources use this first: it is synchronous, so no
  /// "연결 끊김" toast can fire while the teardown runs.
  void stopReconnecting() {
    _shouldReconnect = false;
    _currentRetry = 0;
    _generation++;
    _parked = null;
  }

  /// True from a completed handshake until the next disconnect of the current
  /// chain, discard, or close.
  bool get isConnected => _connected;

  /// Default true. While false, a dropped connection parks its retry chain
  /// instead of spending budget; setForeground(true) resumes it with a fresh
  /// budget. Synchronous; the resumed chain runs unawaited.
  void setForeground(bool foreground) {
    _foreground = foreground;
    if (!foreground) return;
    final parked = _parked;
    if (parked == null) return;
    _parked = null;
    if (parked.generation != _generation || !_shouldReconnect) return;
    diag('ws.resume', {});
    unawaited(parked.resume());
  }

  /// Releases the channel. Closing one that never finished its handshake never
  /// completes — the sink waits on a socket that will never exist — so both
  /// awaits are bounded. A stuck close here froze Stop and left the mic
  /// recording, because every teardown path runs through this method.
  Future<void> _discardChannel() async {
    final subscription = _subscription;
    final channel = _channel;
    _subscription = null;
    _channel = null;
    _connected = false;

    try {
      await subscription?.cancel().timeout(kWsCloseTimeout);
    } catch (error) {
      logD('ws subscription cancel failed: $error');
    }
    try {
      await channel?.sink.close().timeout(kWsCloseTimeout);
    } catch (error) {
      logD('ws channel close failed: $error');
    }
  }

  Future<void> close() async {
    stopReconnecting();
    await _discardChannel();
  }

  Future<void> connectWithRetry({
    required String sessionId,
    required String webSocketUrl,
    required void Function(String) onText,
    // No default: MIC and URL sessions die by different rules, so the caller
    // has to state which budget applies rather than inherit the wrong one.
    // null = unlimited ([kWsRetryUnlimited]).
    required int? maxRetries,
    Duration initialBackoff = const Duration(seconds: 1),
    Duration maxBackoff = kWsMaxBackoff,
    void Function(int attempt)? onReconnectAttempt,
    void Function()? onReconnected,
    void Function(Object error)? onPermanentFailure,
    // Called once each time a drop parks the chain (app not in foreground).
    // The next event for this chain is onReconnectAttempt(1) on resume.
    void Function()? onParked,
  }) async {
    logD('WS connect (retry) session=${maskId(sessionId)} raw=${maskUrl(webSocketUrl)}');
    _shouldReconnect = true;
    diag('ws.connect', {
      'lang': Uri.parse(webSocketUrl).queryParameters['lang'],
    });
    _currentRetry = 0;
    _parked = null;
    final generation = ++_generation;
    bool isCurrent() => generation == _generation && _shouldReconnect;

    // Declared first so attemptConnect's listeners can schedule a retry, and
    // assigned below once retryConnect exists.
    late final Future<void> Function() retryConnect;

    Future<void> attemptConnect() async {
      if (!isCurrent()) return;
      final url = _buildUri(webSocketUrl);
      logD(
        'webSocket url (session ${maskId(sessionId)}, retry #$_currentRetry): '
        '${maskUrl(url)}',
      );
      // The previous attempt's channel may have died mid-handshake; discarding
      // it must not stall the retry that is trying to replace it.
      await _discardChannel();
      // The discard can take seconds; a newer chain may have started meanwhile.
      if (!isCurrent()) return;
      final channel = IOWebSocketChannel.connect(
        url,
        headers: _headers,
        pingInterval: _pingInterval,
        connectTimeout: kWsConnectTimeout,
      );
      _channel = channel;
      // connect() returns before the socket is open; ready completes only
      // after the handshake, so a failed connection throws here instead of
      // being mistaken for a live connection.
      try {
        await channel.ready;
      } catch (_) {
        // A channel that failed its handshake can never close cleanly, so
        // leaving it in _channel would make the next retry's discard wait out
        // kWsCloseTimeout. Release it in the background instead.
        if (identical(_channel, channel)) _channel = null;
        unawaited(
          channel.sink
              .close()
              .timeout(kWsCloseTimeout)
              .catchError((Object e) => logD('ws channel close failed: $e')),
        );
        rethrow;
      }
      if (!isCurrent()) {
        // Superseded mid-handshake. The field may already hold a newer
        // chain's channel, so only this attempt's own socket is released.
        if (identical(_channel, channel)) _channel = null;
        unawaited(
          channel.sink.close().timeout(kWsCloseTimeout).catchError((_) {}),
        );
        return;
      }
      _subscription = channel.stream.listen(
          (event) {
            logD('event : $event');
            if (_isPingEvent(event)) {
              return;
            }
            onText(event);
          },
        onDone: () => unawaited(
          _handleDisconnect(
            generation: generation,
            closeCode: channel.closeCode,
            maxRetries: maxRetries,
            initialBackoff: initialBackoff,
            maxBackoff: maxBackoff,
            onReconnectAttempt: onReconnectAttempt,
            onReconnected: onReconnected,
            onPermanentFailure: onPermanentFailure,
            onParked: onParked,
            attemptConnect: retryConnect,
          ),
        ),
        onError: (e) => unawaited(
          _handleDisconnect(
            generation: generation,
            error: e,
            closeCode: channel.closeCode,
            maxRetries: maxRetries,
            initialBackoff: initialBackoff,
            maxBackoff: maxBackoff,
            onReconnectAttempt: onReconnectAttempt,
            onReconnected: onReconnected,
            onPermanentFailure: onPermanentFailure,
            onParked: onParked,
            attemptConnect: retryConnect,
          ),
        ),
        // A dying socket can emit onError followed by onDone, which would
        // run _handleDisconnect twice per drop (double counter bump, broken
        // backoff). Cancelling on error keeps it to exactly one.
        cancelOnError: true,
      );
      _connected = true;

      if (_currentRetry > 0) {
        diag('ws.reconnect.ok', {'attempts': _currentRetry});
        onReconnected?.call();
        _currentRetry = 0;
      }
    }

    // Reconnect attempts swallow their failure and schedule the next one, so
    // the retry loop runs in the background instead of on the caller's stack.
    retryConnect = () async {
      try {
        await attemptConnect();
      } catch (e) {
        unawaited(
          _handleDisconnect(
            generation: generation,
            error: e,
            closeCode: _channel?.closeCode,
            maxRetries: maxRetries,
            initialBackoff: initialBackoff,
            maxBackoff: maxBackoff,
            onReconnectAttempt: onReconnectAttempt,
            onReconnected: onReconnected,
            onPermanentFailure: onPermanentFailure,
            onParked: onParked,
            attemptConnect: retryConnect,
          ),
        );
      }
    };

    // The first connection is the caller's business: it awaits this and learns
    // right away whether the session is usable. Only later drops are retried.
    await attemptConnect();
  }

  Future<void> _handleDisconnect({
    required int generation,
    Object? error,
    int? closeCode,
    required int? maxRetries,
    required Duration initialBackoff,
    required Duration maxBackoff,
    required void Function(int attempt)? onReconnectAttempt,
    required void Function()? onReconnected,
    required void Function(Object error)? onPermanentFailure,
    required void Function()? onParked,
    required Future<void> Function() attemptConnect,
  }) async {
    if (generation != _generation || !_shouldReconnect) {
      logD('ws closed manually');
      return;
    }

    _connected = false;
    logD('ws disconnected: $error (close code $closeCode)');
    diag('ws.disconnect', {
      'code': closeCode,
      'err': describeError(error),
      'retry': _currentRetry,
    });

    if (closeCode == kWsSessionNotFound || closeCode == kWsSessionEnded) {
      // The server says this session is not live. Nothing to come back to, so
      // stop here instead of spending the rest of the budget on a dead id.
      logD('ws session gone (close code $closeCode) — giving up');
      diag('ws.giveup', {
        'code': closeCode,
        'reason':
            closeCode == kWsSessionEnded ? 'session-ended' : 'session-not-found',
      });
      _shouldReconnect = false;
      onPermanentFailure?.call(WsSessionOver(closeCode!));
      return;
    }

    Future<void> retry() async {
      _currentRetry += 1;
      onReconnectAttempt?.call(_currentRetry);
      await Future.delayed(
        wsRetryBackoff(
          _currentRetry,
          initial: initialBackoff,
          max: maxBackoff,
        ),
      );
      await attemptConnect();
    }

    if (!_foreground) {
      // The OS may cut the network while the screen is off, so retries made
      // now would only burn the budget. Wait for the app to come back.
      diag('ws.park', {'retry': _currentRetry});
      _parked = (
        generation: generation,
        resume: () {
          _currentRetry = 0;
          return retry();
        },
      );
      onParked?.call();
      return;
    }

    if (wsShouldRetry(_currentRetry, maxRetries)) {
      await retry();
    } else {
      // Distinguished from the close-code giveup above: this one means the
      // retry budget ran out, which is a different fix than a dead session.
      diag('ws.giveup', {
        'reason': 'budget-exhausted',
        'attempts': _currentRetry,
      });
      onPermanentFailure?.call(error ?? 'connection closed');
    }
  }

  bool _isPingEvent(dynamic event) {
    if (event is Map && event['type'] == 'ping') {
      _channel?.sink.add(jsonEncode({'type': 'pong'}));
      return true;
    }
    if (event is String) {
      try {
        final decoded = jsonDecode(event);
        if (decoded is Map && decoded['type'] == 'ping') {
          _channel?.sink.add(jsonEncode({'type': 'pong'}));
          return true;
        }
      } catch (_) {
        // Ignore malformed json, treat as non-ping
      }
    }
    return false;
  }
}
