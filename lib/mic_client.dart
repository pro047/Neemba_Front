import 'dart:async';
import 'dart:convert';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';
import 'package:mvp/api_config.dart';
import 'package:http/http.dart' as http;
import 'package:mvp/diagnostics.dart';
import 'package:mvp/log.dart';
import 'package:mvp/start_request.dart';
import 'package:mvp/type.dart';

class MicClient {
  final ApiConfig config;
  // Null in production: each POST then goes through the top-level `http.post`.
  final http.Client? _httpClient;
  final ConnectivityCheck _checkConnectivity;
  MicClient(
    this.config, {
    http.Client? httpClient,
    ConnectivityCheck? checkConnectivity,
  }) : _httpClient = httpClient,
       _checkConnectivity =
           checkConnectivity ?? (() => Connectivity().checkConnectivity());

  Future<http.Response> _postJson(Uri url, Map<String, String> payload) {
    final post = _httpClient?.post ?? http.post;
    return post(
      url,
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode(payload),
    );
  }

  Future<String> ping() async {
    try {
      logD('Call => ${config.httpUrl}/api/mic/ping');
      final url = Uri.parse('${config.httpUrl}/api/mic/ping');
      final response = await http.get(url).timeout(const Duration(seconds: 5));

      logD(
        'res <= status = ${response.statusCode} headers = ${response.headers} body = ${response.body}',
      );

      return response.body;
    } catch (err) {
      logD(err);
      throw Exception('$err');
    }
  }

  /// Takes the controller, not a `WidgetRef`, for the same reason [stopSession]
  /// takes neither: the POST outlives the widget. A tab swipe during the ~3s
  /// call disposes the State, and a Ref used after that throws — which left the
  /// result stuck on AsyncLoading (permanent "Starting…") and stranded the
  /// session the server had just created. A controller stays valid.
  Future<void> startMic(
    StateController<AsyncValue<StartSessionResponse?>> resultController, {
    required String sourceLang,
    required String targetLang,
  }) async {
    try {
      resultController.state = const AsyncLoading();
      final url = Uri.parse('${config.httpUrl}/api/mic/start');
      logD(
        'Start button (mic) -> POST $url payload={"sourceLang":"$sourceLang","targetLang":"$targetLang"}',
      );
      final elapsed = Stopwatch()..start();
      // A hung server would otherwise keep the Start button spinning for
      // minutes; guard absorbs the timeout into an AsyncError.
      var result = await AsyncValue.guard<StartSessionResponse?>(
        () => awaitWithLateCleanup<StartSessionResponse>(
          _postStart(url, sourceLang: sourceLang, targetLang: targetLang),
          // Never written to the controller: the caller has already reported
          // the failure, so this client is the only owner left to stop it.
          onLateValue: (session) => _stopLateSession(session, elapsed),
        ),
      );
      // Taken before the network check so it measures the POST alone.
      final ms = elapsed.elapsedMilliseconds;
      if (result.hasError) {
        result = AsyncError(
          await classifyStartError(result.error!, _checkConnectivity),
          result.stackTrace!,
        );
      }
      logD('result $result');
      // guard turns the failure into an AsyncError rather than a throw, so the
      // catch below never sees it. This is the only place a start failure is
      // observable, and its absence is why the 2026-08-20 outage — immediate
      // failure against a healthy server — was never explained. The error type
      // alone separates DNS from timeout from TLS from a 5xx.
      diag(result.hasError ? 'mic.start.fail' : 'mic.start.ok', {
        'ms': ms,
        'ep': '/api/mic/start',
        if (result.hasError)
          ...startFailureDiagFields(result.error)
        else
          'sid': maskId(result.value?.sessionId),
      });
      resultController.state = result;
    } catch (err) {
      logD('start err : $err');
      throw Exception('start error');
    }
  }

  /// POST and parse as one future, so an unparsable late reply counts as a
  /// failure and nothing is stopped.
  Future<StartSessionResponse> _postStart(
    Uri url, {
    required String sourceLang,
    required String targetLang,
  }) async {
    final response = await _postJson(url, {
      'sourceLang': sourceLang,
      'targetLang': targetLang,
    });
    ensureStartStatusOk(response.statusCode);
    final data = jsonDecode(response.body);
    return StartSessionResponse.fromJson(data);
  }

  /// Stops a session that the server created after the start timed out.
  void _stopLateSession(StartSessionResponse session, Stopwatch sinceStart) {
    diag('mic.start.late.stop', {
      'sid': maskId(session.sessionId),
      'ms': sinceStart.elapsedMilliseconds,
    });
    unawaited(
      stopSession(session.sessionId).catchError((Object error) {
        logD('late mic session stop failed: $error');
      }),
    );
  }

  /// No `ref` parameter: this runs after the caller's widget is disposed, and
  /// a Ref is unusable at that point — taking one invites a caller to reach
  /// through it and crash.
  Future<void> stopSession(String sessionId) async {
    final url = Uri.parse('${config.httpUrl}/api/mic/stop');
    final elapsed = Stopwatch()..start();
    diag('mic.stop.req', {'sid': maskId(sessionId)});
    try {
      await _postJson(url, {'sessionId': sessionId})
          // A hung stop would otherwise strand the dead session in state and
          // get re-issued on the next teardown.
          .timeout(const Duration(seconds: 10));
      diag('mic.stop.ok', {'ms': elapsed.elapsedMilliseconds});
    } catch (error) {
      // rethrow leaves every caller's handling exactly as it was; the record
      // exists so a teardown that burns the full 10s timeout is legible
      // afterwards instead of just looking slow.
      diag('mic.stop.fail', {
        'ms': elapsed.elapsedMilliseconds,
        'err': describeError(error),
      });
      rethrow;
    }
  }
}
