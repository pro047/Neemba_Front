import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';
import 'package:mvp/app_update.dart';
import 'package:mvp/diagnostics.dart';
import 'package:mvp/provider/mic_result_provider.dart';
import 'package:mvp/provider/result_provider.dart';
import 'package:mvp/provider/screen_awake_provider.dart';
import 'package:mvp/screen_awake.dart';
import 'package:mvp/type.dart';

/// True from the moment either tab starts its start POST until Stop or failure
/// clears the result, plus while the screen is held awake.
bool isTranslationSessionActive({
  required bool screenAwakeHeld,
  required AsyncValue<StartSessionResponse?> micResult,
  required AsyncValue<StartSessionResponse?> rtmpResult,
}) {
  bool active(AsyncValue<StartSessionResponse?> result) =>
      result.isLoading || (!result.hasError && result.value != null);

  return screenAwakeHeld || active(micResult) || active(rtmpResult);
}

const String kUpdatePromptTitle = 'A new version is available';
String updatePromptBody(String version) =>
    'Neemba $version is ready to install.';
const String kUpdateActionUpdate = 'Update';
const String kUpdateActionLater = 'Later';
const String kUpdateDownloadingTitle = 'Downloading update';
const String kUpdateActionCancel = 'Cancel';
const String kUpdateDownloadFailedMessage =
    "Couldn't download the update. It will try again next time you open the app.";
const String kUpdateInstallFailedMessage =
    "Couldn't open the installer. It will try again next time you open the app.";
const String kUpdateNeedsPermissionMessage =
    'To install the update, allow this app to install unknown apps.';
const String kUpdateStillNotAllowedMessage =
    'Installing is still not allowed. Tap Open settings, find neemba in the list, and turn it on.';
const String kUpdateActionOpenSettings = 'Open settings';
const String kUpdateActionContinueInstall = 'Continue install';
const String kUpdateActionClose = 'Close';

/// Checks for a new release once per app run and offers it over [child].
class AppUpdateHost extends ConsumerStatefulWidget {
  const AppUpdateHost({
    super.key,
    required this.child,
    this.service,
    this.record,
  });

  final Widget child;
  final AppUpdateService? service;
  final UpdateEventRecorder? record;

  @override
  ConsumerState<AppUpdateHost> createState() => _AppUpdateHostState();
}

class _AppUpdateHostState extends ConsumerState<AppUpdateHost> {
  late final AppUpdateService _service;
  late final ScreenAwakeController _screenAwake;
  late final StateController<AsyncValue<StartSessionResponse?>> _micResult;
  late final StateController<AsyncValue<StartSessionResponse?>> _rtmpResult;
  bool _installing = false;

  @override
  void initState() {
    super.initState();
    _service = widget.service ?? DefaultAppUpdateService();
    // Cached because `ref` must not be used after an await.
    _screenAwake = ref.read(screenAwakeProvider);
    _micResult = ref.read(micResultProvider.notifier);
    _rtmpResult = ref.read(startSessionResultProvider.notifier);
    WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(_run()));
  }

  @override
  Widget build(BuildContext context) => widget.child;

  void _record(String action, ReleaseInfo release) {
    final record = widget.record ?? (event, fields) => diag(event, fields);
    record('update.prompt', {'action': action, 'latest': release.tag});
  }

  void _showMessage(String message) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _run() async {
    final release = await _service.check();
    if (!mounted || release == null) return;
    if (isTranslationSessionActive(
      screenAwakeHeld: _screenAwake.isHeld,
      micResult: _micResult.state,
      rtmpResult: _rtmpResult.state,
    )) {
      _record('skipped_session', release);
      return;
    }

    final accepted = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => AlertDialog(
        title: const Text(kUpdatePromptTitle),
        content: Text(updatePromptBody(release.version)),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text(kUpdateActionLater),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text(kUpdateActionUpdate),
          ),
        ],
      ),
    );
    if (!mounted) return;
    // System back dismisses the prompt too and counts as Later.
    if (accepted != true) {
      _record('later', release);
      return;
    }
    _record('update', release);
    await _download(release);
  }

  Future<void> _download(ReleaseInfo release) async {
    final cancel = DownloadCancel();
    final progress = ValueNotifier<(int, int?)>((0, release.apkSize));
    final navigator = Navigator.of(context, rootNavigator: true);
    // Held as a route so exactly this dialog can be removed later, even if the
    // download ends before it was ever built.
    late final DialogRoute<void> route;
    route = DialogRoute<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _ProgressDialog(
        progress: progress,
        onCancel: () {
          cancel.cancel();
          _close(navigator, route);
        },
      ),
    );
    unawaited(navigator.push(route));

    final outcome = await _service.download(
      release,
      onProgress: (received, total) => progress.value = (received, total),
      cancel: cancel,
    );
    // Cancel already closed the dialog; nothing else is shown.
    if (cancel.isCancelled) return;
    _close(navigator, route);
    if (!mounted) return;

    switch (outcome) {
      case DownloadCancelled():
        break;
      case DownloadFailed():
        _showMessage(kUpdateDownloadFailedMessage);
      case DownloadDone(:final path):
        await _install(path);
    }
  }

  void _close(NavigatorState navigator, Route<void> route) {
    if (route.isActive && navigator.mounted) {
      navigator.removeRoute(route);
    }
  }

  Future<void> _install(String path) async {
    final outcome = await _service.install(path);
    if (!mounted) return;
    switch (outcome) {
      case InstallOutcome.started:
        break;
      case InstallOutcome.failed:
        _showMessage(kUpdateInstallFailedMessage);
      case InstallOutcome.needsPermission:
        await _showPermissionGuide(path);
    }
  }

  Future<void> _showPermissionGuide(String path) {
    final stillNotAllowed = ValueNotifier<bool>(false);
    return showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => AlertDialog(
        scrollable: true,
        content: ValueListenableBuilder<bool>(
          valueListenable: stillNotAllowed,
          builder: (_, show, _) => Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(kUpdateNeedsPermissionMessage),
              if (show) ...[
                const SizedBox(height: 12),
                const Text(kUpdateStillNotAllowedMessage),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text(kUpdateActionClose),
          ),
          TextButton(
            onPressed: () => unawaited(_service.openInstallSettings()),
            child: const Text(kUpdateActionOpenSettings),
          ),
          TextButton(
            onPressed: () => unawaited(
              _continueInstall(dialogContext, path, stillNotAllowed),
            ),
            child: const Text(kUpdateActionContinueInstall),
          ),
        ],
      ),
    );
  }

  Future<void> _continueInstall(
    BuildContext dialogContext,
    String path,
    ValueNotifier<bool> stillNotAllowed,
  ) async {
    if (_installing) return;
    _installing = true;
    final route = ModalRoute.of(dialogContext);
    final navigator = Navigator.of(dialogContext);
    final outcome = await _service.install(path);
    _installing = false;
    // Close may have dismissed the guide while the install call was pending.
    if (!mounted || route == null || !route.isActive) return;
    if (outcome == InstallOutcome.needsPermission) {
      // Shown inside the guide; a SnackBar would sit behind it.
      stillNotAllowed.value = true;
      return;
    }
    navigator.removeRoute(route);
    // The guide is closed first so the message is not hidden behind it.
    if (outcome == InstallOutcome.failed) {
      _showMessage(kUpdateInstallFailedMessage);
    }
  }
}

class _ProgressDialog extends StatelessWidget {
  const _ProgressDialog({required this.progress, required this.onCancel});

  final ValueNotifier<(int, int?)> progress;
  final VoidCallback onCancel;

  static String _megabytes(int bytes) =>
      '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      child: AlertDialog(
        title: const Text(kUpdateDownloadingTitle),
        content: ValueListenableBuilder<(int, int?)>(
          valueListenable: progress,
          builder: (_, value, _) {
            final (received, total) = value;
            final known = total != null && total > 0;
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                LinearProgressIndicator(
                  value: known ? (received / total).clamp(0.0, 1.0) : 0,
                ),
                const SizedBox(height: 12),
                Text(
                  known
                      ? '${_megabytes(received)} / ${_megabytes(total)}'
                      : _megabytes(received),
                ),
              ],
            );
          },
        ),
        actions: [
          TextButton(
            onPressed: onCancel,
            child: const Text(kUpdateActionCancel),
          ),
        ],
      ),
    );
  }
}
