import 'dart:async';
import 'dart:io' show SocketException;

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:http/http.dart' as http;
import 'package:mvp/diagnostics.dart' show describeError;

/// Start POST budget for both tabs (PRD decision 1: same as MIC start and stop).
const Duration kStartRequestTimeout = Duration(seconds: 10);

/// Upper bound on the device network check after a connection failure.
const Duration kConnectivityCheckTimeout = Duration(seconds: 1);

/// PRD decision 3. English UI copy.
const String kStartTimeoutMessage =
    'Server is not responding. Please try again.';
const String kStartFailedMessage =
    "Couldn't start translation. Please try again.";
const String kStartOfflineMessage =
    "You're offline. Check your internet connection and try again.";
const String kStartUnreachableMessage =
    "Couldn't reach the server. Please try again later.";
const String kStartServerErrorMessage =
    "The server couldn't start translation. Please try again later.";

typedef ConnectivityCheck = Future<List<ConnectivityResult>> Function();

/// Result of the device network check.
enum NetworkCheck { offline, online, unknown }

/// Start POST answered with a non-2xx status. Carries no body.
class StartHttpStatusException implements Exception {
  const StartHttpStatusException(this.statusCode);
  final int statusCode;

  /// 400..599 inclusive.
  bool get isServerError => statusCode >= 400 && statusCode <= 599;

  @override
  String toString() => 'StartHttpStatusException: $statusCode';
}

/// Start POST failed to connect; [network] is the device check taken after.
class StartConnectionFailure implements Exception {
  const StartConnectionFailure(this.cause, {required this.network});

  /// The original ClientException/SocketException.
  final Object cause;
  final NetworkCheck network;

  bool get offline => network == NetworkCheck.offline;
}

/// Throws [StartHttpStatusException] unless 200 <= statusCode <= 299.
void ensureStartStatusOk(int statusCode) {
  if (statusCode < 200 || statusCode > 299) {
    throw StartHttpStatusException(statusCode);
  }
}

/// http.ClientException or SocketException (covers _ClientSocketException).
bool isConnectionFailure(Object? error) =>
    error is http.ClientException || error is SocketException;

/// True only for a non-empty list whose every element is
/// [ConnectivityResult.none].
bool isOfflineResult(List<ConnectivityResult> results) =>
    results.isNotEmpty &&
    results.every((result) => result == ConnectivityResult.none);

/// Runs [check] bounded by [timeout]. Never throws: a throw or a timeout is
/// [NetworkCheck.unknown].
Future<NetworkCheck> checkNetwork(
  ConnectivityCheck check, {
  Duration timeout = kConnectivityCheckTimeout,
}) async {
  try {
    final results = await check().timeout(timeout);
    return isOfflineResult(results)
        ? NetworkCheck.offline
        : NetworkCheck.online;
  } catch (_) {
    return NetworkCheck.unknown;
  }
}

/// Wraps a connection failure in [StartConnectionFailure]. Anything else is
/// returned unchanged and [check] is not called. Never throws.
Future<Object> classifyStartError(
  Object error,
  ConnectivityCheck check, {
  Duration timeout = kConnectivityCheckTimeout,
}) async {
  if (!isConnectionFailure(error)) return error;
  return StartConnectionFailure(
    error,
    network: await checkNetwork(check, timeout: timeout),
  );
}

/// Picks the snackbar text for a failed start from the AsyncError's error
/// (PRD FR-2).
String startFailureMessage(Object? error) => switch (error) {
  TimeoutException() => kStartTimeoutMessage,
  StartHttpStatusException(isServerError: true) => kStartServerErrorMessage,
  StartConnectionFailure(offline: true) => kStartOfflineMessage,
  StartConnectionFailure() => kStartUnreachableMessage,
  _ when isConnectionFailure(error) => kStartUnreachableMessage,
  _ => kStartFailedMessage,
};

/// Failure-only fields for '*.start.fail' (caller adds 'ms' and 'ep').
Map<String, Object?> startFailureDiagFields(Object? error) => {
  'err': describeError(
    error is StartConnectionFailure ? error.cause : error,
  ),
  if (error is StartHttpStatusException) 'status': error.statusCode,
  if (error is StartConnectionFailure) 'net': error.network.name,
};

/// Awaits [request] for at most [timeout].
/// - completes in time: returns its value / rethrows its error; [onLateValue]
///   is never called.
/// - times out: throws [TimeoutException]; if [request] later completes with a
///   value, calls [onLateValue] with it exactly once. A late error is swallowed.
Future<T> awaitWithLateCleanup<T>(
  Future<T> request, {
  Duration timeout = kStartRequestTimeout,
  required void Function(T lateValue) onLateValue,
}) {
  return request.timeout(
    timeout,
    onTimeout: () {
      // Listens on the original future: the timeout does not cancel it, and
      // without a listener whatever the server created would be lost.
      request.then<void>(onLateValue, onError: (Object _) {});
      throw TimeoutException('start request timed out', timeout);
    },
  );
}
