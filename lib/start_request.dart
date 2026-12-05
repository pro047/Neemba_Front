import 'dart:async';

/// Start POST budget for both tabs (PRD decision 1: same as MIC start and stop).
const Duration kStartRequestTimeout = Duration(seconds: 10);

/// PRD decision 3. English UI copy.
const String kStartTimeoutMessage =
    'Server is not responding. Please try again.';
const String kStartFailedMessage = 'create session failed';

/// Picks the snackbar text for a failed start from the AsyncError's error.
/// TimeoutException -> [kStartTimeoutMessage]; anything else (incl. null) ->
/// [kStartFailedMessage].
String startFailureMessage(Object? error) =>
    error is TimeoutException ? kStartTimeoutMessage : kStartFailedMessage;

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
