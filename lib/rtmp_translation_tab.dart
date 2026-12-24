import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';
import 'package:mvp/language_option.dart';
import 'package:mvp/link_status.dart';
import 'package:mvp/diagnostics.dart';
import 'package:mvp/listen_service.dart';
import 'package:mvp/log.dart';
import 'package:mvp/provider/input_state_provider.dart';
import 'package:mvp/provider/listen_service_provider.dart';
import 'package:mvp/provider/rest_client_provider.dart';
import 'package:mvp/provider/result_provider.dart';
import 'package:mvp/provider/screen_change_provider.dart';
import 'package:mvp/provider/ws_client_provider.dart';
import 'package:mvp/provider/screen_awake_provider.dart';
import 'package:mvp/rest_client.dart';
import 'package:mvp/screen_awake.dart';
import 'package:mvp/session_notice.dart';
import 'package:mvp/start_request.dart';
import 'package:mvp/subtitle_list_view.dart';
import 'package:mvp/mic_server_tts_service.dart';
import 'package:mvp/type.dart';
import 'package:mvp/ws_client.dart';

class RtmpTranslationTab extends ConsumerStatefulWidget {
  static const Key subtitleBoxKey = Key('rtmp-subtitle-box');

  final MicServerTtsService service;
  const RtmpTranslationTab({super.key, required this.service});

  @override
  ConsumerState<ConsumerStatefulWidget> createState() =>
      _RtmpTranslationTabState();
}

class _RtmpTranslationTabState extends ConsumerState<RtmpTranslationTab>
    with WidgetsBindingObserver {
  static const String _awakeOwner = 'rtmp';
  String sourceLangCode = 'ko-KR',
      targetLangCode = englishTargetLanguage.translationCode;
  late final MicServerTtsService textToSpeechService;
  // Cached in initState so teardown never needs `ref` after dispose.
  late final WsClient wsClient;
  late final RestClient restClient;
  late final ScreenAwakeController screenAwake;
  late final ListenServiceController listenService;
  late final ScreenFlowController screenFlowController;
  late final StateController<AsyncValue<StartSessionResponse?>>
  startSessionResultController;
  List<String> texts = <String>[];
  bool _isStartingRtmp = false;
  LinkStatus? _linkStatus;

  // Callbacks outlive the State, so every one goes through the mounted guard.
  void _applyLinkEvent(LinkEvent event) {
    if (!mounted) return;
    setState(() => _linkStatus = linkStatusAfter(_linkStatus, event));
  }

  TargetLanguageOption get _targetLanguage =>
      targetLanguageOptionForCode(targetLangCode);

  @override
  void initState() {
    textToSpeechService = widget.service;
    textToSpeechService.speakingIndexListenable.addListener(
      _onSpeakingIndexChanged,
    );
    wsClient = ref.read(rtmpWsClientProvider);
    restClient = ref.read(restClientProvider);
    screenFlowController = ref.read(rtmpScreenFlowProvider.notifier);
    startSessionResultController = ref.read(
      startSessionResultProvider.notifier,
    );
    screenAwake = ref.read(screenAwakeProvider);
    listenService = ref.read(listenServiceProvider);
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    wsClient.setForeground(
      wsForegroundFor(
        lifecycle: WidgetsBinding.instance.lifecycleState,
        serviceRunning: listenService.isRunning,
      ),
    );
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    wsClient.setForeground(
      wsForegroundFor(
        lifecycle: state,
        serviceRunning: listenService.isRunning,
      ),
    );
  }

  /// While the foreground service runs, the socket is kept alive (no park)
  /// even with the screen off.
  void _syncWsForeground() {
    if (!mounted) {
      return;
    }
    wsClient.setForeground(
      wsForegroundFor(
        lifecycle: WidgetsBinding.instance.lifecycleState,
        serviceRunning: listenService.isRunning,
      ),
    );
  }

  /// Reads the notification status without blocking Start. Uses only the
  /// controller cached in initState (never `ref`) because it outlives awaits.
  Future<void> _noticeIfNotificationDenied() async {
    final status = await listenService.notificationPermissionStatus();
    if (!mounted) {
      // Not claimed, so the next Start still gets its chance.
      return;
    }
    if (listenService.claimNotificationNotice(status)) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text(kNotificationPermissionNotice)),
      );
    }
  }

  void _onSpeakingIndexChanged() {
    if (!mounted) return;
    setState(() {});
  }

  @override
  void dispose() {
    textToSpeechService.speakingIndexListenable.removeListener(
      _onSpeakingIndexChanged,
    );
    // Uses the instance cached in initState (never `ref`). The service stays
    // usable for the next mount; only the provider's onDispose closes it.
    unawaited(textToSpeechService.stop());
    WidgetsBinding.instance.removeObserver(this);
    // Idempotent: a State that never held the screen awake releases nothing.
    screenAwake.release(_awakeOwner);
    listenService.stop(_awakeOwner);
    _syncWsForeground();
    // Swiping to the other tab disposes this State. `ref` is already unsafe
    // here (Riverpod throws once the widget is deactivated), so dispose talks
    // only to the notifiers cached in initState.
    final session = startSessionResultController.state.value;
    if (session != null) {
      _resetSessionStateLater();
      // Guarded here rather than inside _shutdownSession, which now always
      // closes the socket for the Stop button's sake. A State that TabBarView
      // built and dropped mid-drag never owned a session, and running the
      // teardown anyway would spend diag records on nothing.
      unawaited(_shutdownSession(session));
    }
    super.dispose();
  }

  void _setStartingRtmp(bool value) {
    if (!mounted) {
      return;
    }
    setState(() {
      _isStartingRtmp = value;
    });
  }

  /// Start is not re-entrant: connectWithRetry can run for seconds, and a
  /// second press would re-enter the shared WsClient, resetting the first
  /// chain's retry counter and racing two chains over one channel.
  Future<void> _handleRtmpStart() async {
    // Pinned before any await: the dropdown stays live while the POST runs.
    final targetLang = targetLangCode;
    _setStartingRtmp(true);
    try {
      ref.read(inputStateProvider.notifier).state = InputState.rtmp;
      // Not awaited: an unmocked channel reply can land outside fake-async.
      unawaited(_noticeIfNotificationDenied());

      await restClient.startSession(
        // The controller, not `ref`: this await can outlive the widget when
        // the tab is swiped.
        startSessionResultController,
        sourceLang: sourceLangCode,
        targetLang: targetLang,
      );

      if (!mounted) {
        // dispose() does NOT own this one. It captured state while the POST
        // was still in flight, saw AsyncLoading (value null) and returned
        // early, so the session that just arrived belongs to nobody — stop it
        // here or it is stranded on the server with no id left to stop it by.
        await _stopOrphanSession();
        return;
      }

      // AsyncValue.guard swallows the failure into an AsyncError, so the null
      // check has to come BEFORE the screen flips — otherwise a failed start
      // lands on a "translating" screen with no session.
      final value = startSessionResultController.state.value;
      if (value == null) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              startFailureMessage(startSessionResultController.state.error),
            ),
          ),
        );
        return;
      }

      _applyLinkEvent(LinkEvent.sessionStarted);
      screenFlowController.start();
      screenAwake.hold(_awakeOwner);
      unawaited(
        listenService
            .start(_awakeOwner, ListenServiceType.mediaPlayback)
            .then((_) => _syncWsForeground()),
      );

      await wsClient.connectWithRetry(
        sessionId: value.sessionId,
        webSocketUrl: wsUrlWithLang(value.webSocketUrl, targetLang),
        onText: onText,
        maxRetries: kWsRetryUnlimited,
        onReconnectAttempt: (_) => _applyLinkEvent(LinkEvent.reconnectAttempt),
        onReconnected: () => _applyLinkEvent(LinkEvent.reconnected),
        onParked: () => _applyLinkEvent(LinkEvent.parked),
        onPermanentFailure: (error) {
          // Same dispose-safety as the callbacks above: this can fire minutes
          // after Stop.
          screenAwake.release(_awakeOwner);
          listenService.stop(_awakeOwner);
          _syncWsForeground();
          if (!mounted) {
            return;
          }
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(permanentFailureMessage(error))),
          );
          screenFlowController.reset();
        },
      );

      if (!mounted) {
        return;
      }
      texts = [];
      setState(() {
        _linkStatus = linkStatusAfter(_linkStatus, LinkEvent.firstConnected);
      });
    } catch (error) {
      await _handleRtmpStartFailure(error);
    } finally {
      // Every exit path — early return, throw, success — releases the button.
      _setStartingRtmp(false);
    }
  }

  /// Stops a session that arrived after dispose() already captured state, so
  /// nobody else owns it. Reads the controller directly (never `ref`), which is
  /// the whole reason startSession takes a controller.
  Future<void> _stopOrphanSession() async {
    final orphan = startSessionResultController.state.value;
    if (orphan == null) {
      return;
    }
    startSessionResultController.state = const AsyncValue.data(null);
    // Same signature as the MIC tab's orphan path: nothing on screen can show
    // this, so the record is the only trace.
    diag('rtmp.orphan.stop', {'sid': maskId(orphan.sessionId)});
    try {
      await restClient.stopSession(orphan.sessionId);
    } catch (error) {
      logD('orphan rtmp session stop failed: $error');
    }
  }

  /// The first connection is awaited now, so its failure arrives here as a
  /// throw. Leaving the session alive on the server would strand it.
  Future<void> _handleRtmpStartFailure(Object error) async {
    logD('rtmp start failure: $error');
    screenAwake.release(_awakeOwner);
    listenService.stop(_awakeOwner);
    _syncWsForeground();
    if (!mounted) {
      return;
    }
    screenFlowController.reset();
    await wsClient.close();

    final session = startSessionResultController.state.value;
    if (session != null) {
      startSessionResultController.state = const AsyncValue.data(null);
      try {
        await restClient.stopSession(session.sessionId);
      } catch (stopError) {
        logD('rtmp session stop failed: $stopError');
      }
    }

    if (!mounted) {
      return;
    }
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text(kStartFailedMessage)));
  }

  /// Riverpod rejects provider mutations made during a widget life-cycle,
  /// dispose included, so the reset runs one event-loop turn later. By then the
  /// container itself may be gone (whole-app teardown), hence the guard.
  void _resetSessionStateLater() {
    // A microtask, not Future(): it still runs after dispose returns, but it
    // leaves no pending Timer behind for a widget test that ends mid-session.
    Future.microtask(() {
      try {
        screenFlowController.reset();
        startSessionResultController.state = const AsyncValue.data(null);
      } catch (error) {
        logD('rtmp session state reset skipped: $error');
      }
    });
  }

  /// Mirrors the MIC tab: the local socket first, then the server session if we
  /// still own one. Callers with no session still get the local half, because
  /// the Stop button clears the provider before calling in.
  ///
  /// Three stamps, not four — this tab has no capture stage to release.
  Future<void> _shutdownSession(StartSessionResponse? session) async {
    screenAwake.release(_awakeOwner);
    listenService.stop(_awakeOwner);
    _syncWsForeground();
    // Synchronous, so no "연결 끊김" toast fires during teardown.
    wsClient.stopReconnecting();
    final elapsed = Stopwatch()..start();
    diag('rtmp.shutdown.begin', {
      'sid': session == null ? null : maskId(session.sessionId),
    });
    await wsClient.close();
    diag('rtmp.shutdown.socket', {'ms': elapsed.elapsedMilliseconds});

    if (session == null) {
      return;
    }

    try {
      await restClient.stopSession(session.sessionId);
    } catch (error) {
      logD('rtmp session cleanup failed: $error');
    }
    diag('rtmp.shutdown.done', {'ms': elapsed.elapsedMilliseconds});
  }

  void onText(String text) {
    if (!mounted) {
      // Events that land after dispose have nowhere to go — drop them.
      return;
    }
    logD(text);
    texts.add(text);
    unawaited(
      textToSpeechService.enqueue(text, language: _targetLanguage.ttsLocale),
    );
    setState(() {});
  }

  void handleTap(int index) async {
    var usedFallback = false;
    try {
      usedFallback = await textToSpeechService.speakAt(
        index,
        texts[index],
        language: _targetLanguage.ttsLocale,
      );
    } catch (error) {
      logD('rtmp server tts tap failed: $error');
    }
    if (usedFallback && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            "${_targetLanguage.label} voice isn't available. Playing in English instead.",
          ),
        ),
      );
    }
    if (!mounted) {
      return;
    }
    setState(() {});
  }

  //
  @override
  Widget build(BuildContext context) {
    final screenState = ref.watch(rtmpScreenFlowProvider);
    final asyncRtmpResult = ref.watch(startSessionResultProvider);
    final current = textToSpeechService.currentSpeakingIndex;

    Widget waitingView() {
      logD(ref.read(inputStateProvider.notifier).state);
      return Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          children: [
            // Title on the left, link status pinned to the top-right corner.
            Row(
              children: [
                Text(
                  'URL',
                  textAlign: TextAlign.left,
                  style: TextStyle(fontSize: 18),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Align(
                    alignment: Alignment.centerRight,
                    // Not _linkStatus: it keeps the last session's value after Stop.
                    child: const LinkStatusLine(status: null),
                  ),
                ),
              ],
            ),
            Row(
              children: [
                Expanded(
                  child: DropdownButtonFormField<String>(
                    initialValue: sourceLangCode,
                    items: const [
                      DropdownMenuItem(value: 'ko-KR', child: Text('Korean')),
                    ],
                    onChanged: (v) => setState(() {
                      sourceLangCode = v!;
                    }),
                    decoration: const InputDecoration(
                      labelText: 'Source Language',
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: DropdownButtonFormField<String>(
                    initialValue: targetLangCode,
                    items: targetLanguageOptions
                        .map(
                          (option) => DropdownMenuItem(
                            value: option.translationCode,
                            child: Text(option.label),
                          ),
                        )
                        .toList(),
                    onChanged: (v) => setState(() {
                      targetLangCode = v!;
                    }),
                    decoration: const InputDecoration(
                      labelText: 'Target Language',
                    ),
                  ),
                ),
              ],
            ),

            const SizedBox(height: 12),

            SizedBox(
              width: double.infinity,
              child: ElevatedButton(
                onPressed: (asyncRtmpResult.isLoading || _isStartingRtmp)
                    ? null
                    : _handleRtmpStart,
                // Same spinner + label as the MIC tab's Start button.
                child: (asyncRtmpResult.isLoading || _isStartingRtmp)
                    ? const Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          ),
                          SizedBox(width: 12),
                          Text('Starting...'),
                        ],
                      )
                    : const Text('Start'),
              ),
            ),
            const SizedBox(height: 12),
          ],
        ),
      );
    }

    Widget successView() {
      // Bottom only: the AppBar already covers the top inset.
      return SafeArea(
        top: false,
        left: false,
        right: false,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            children: [
              Align(
                alignment: Alignment.centerRight,
                child: LinkStatusLine(status: _linkStatus),
              ),
              Row(
                children: [
                  Expanded(
                    child: InputDecorator(
                      decoration: InputDecoration(labelText: 'Source Language'),
                      child: Text('Korean'),
                    ),
                  ),
                  Expanded(
                    child: InputDecorator(
                      decoration: InputDecoration(labelText: 'Target Language'),
                      child: Text(_targetLanguage.label),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              SizedBox(
                width: double.infinity,
                child: ElevatedButton(
                  onPressed: () async {
                    final session = startSessionResultController.state.value;

                    screenFlowController.reset();
                    // Clear before tearing down. An offline stop used to throw
                    // straight out of onPressed as an uncaught async error, and
                    // the stale session then got stopped a second time from
                    // dispose(); _shutdownSession swallows that throw now, and
                    // clearing first closes the tab-swipe window too.
                    startSessionResultController.state = const AsyncValue.data(
                      null,
                    );

                    // Lines queued before Stop would otherwise keep being read
                    // aloud after the session is gone. Matches the MIC tab.
                    unawaited(textToSpeechService.stop());
                    await _shutdownSession(session);
                  },
                  child: const Text('Stop'),
                ),
              ),
              SizedBox(
                width: double.infinity,
                child: ElevatedButton(
                  onPressed: () {
                    texts = [];
                    // Subtitles that are gone from the screen should not keep
                    // being read aloud. Matches the MIC tab.
                    unawaited(textToSpeechService.stop());
                    setState(() {});
                  },
                  child: Text('Clear Text'),
                ),
              ),
              const SizedBox(height: 12),

              Expanded(
                child: Container(
                  key: RtmpTranslationTab.subtitleBoxKey,
                  decoration: BoxDecoration(
                    border: Border.all(color: Colors.grey, width: 1),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  width: double.infinity,
                  child: SubtitleListView(
                    texts: texts,
                    speakingIndex: current,
                    onTapItem: handleTap,
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }

    Widget errorView(String? msg) {
      return Padding(
        padding: EdgeInsetsGeometry.all(16),
        child: Center(child: Text(msg ?? '')),
      );
    }

    return screenState.when(
      data: (data) {
        switch (data.status) {
          case ScreenState.waiting:
            return waitingView();
          case ScreenState.succeed:
            return successView();
          case ScreenState.failed:
            return errorView(data.error);
        }
      },
      error: (e, st) => errorView(e.toString()),
      loading: () => const Center(child: CircularProgressIndicator()),
    );
  }
}
