import 'dart:async';
import 'dart:ui' show AppLifecycleState;

import 'package:flutter/services.dart';
import 'package:mvp/diagnostics.dart';
import 'package:mvp/log.dart';
import 'package:mvp/screen_awake.dart';

/// Channel name shared with MainActivity.kt.
const String kListenServiceChannelName = 'app.neemba.translation/listen_service';
const String kListenServiceStart = 'start';
const String kListenServiceStop = 'stop';
const String kListenServiceNotificationStatus = 'notificationPermissionStatus';

/// Shown at most once per app run (both tabs share it) when notifications are
/// denied.
const String kNotificationPermissionNotice =
    'Translation may stop when the screen is off. Allow Neemba notifications in Settings.';

enum ListenServiceType {
  /// RTMP session: only playback of the translated audio.
  mediaPlayback('mediaPlayback'),

  /// MIC session: playback plus microphone capture.
  microphoneMediaPlayback('microphoneMediaPlayback');

  const ListenServiceType(this.wireName);
  final String wireName;
}

enum NotificationPermissionStatus { granted, denied, unavailable }

/// Union of what the current owners need: microphone wins.
ListenServiceType effectiveListenServiceType(
  Iterable<ListenServiceType> types,
) {
  for (final type in types) {
    if (type == ListenServiceType.microphoneMediaPlayback) {
      return ListenServiceType.microphoneMediaPlayback;
    }
  }
  return ListenServiceType.mediaPlayback;
}

/// What the RTMP tab hands to WsClient.setForeground.
bool wsForegroundFor({
  required AppLifecycleState? lifecycle,
  required bool serviceRunning,
}) => serviceRunning || isAppForeground(lifecycle);

/// Only an explicit denial that has not been shown yet in this app run.
bool notificationNoticeDue({
  required NotificationPermissionStatus status,
  required bool alreadyShown,
}) => status == NotificationPermissionStatus.denied && !alreadyShown;

abstract interface class ListenServicePlatform {
  /// Never throws. true only when the native side reports startForeground ok.
  Future<bool> start(ListenServiceType type);

  /// Never throws. Idempotent on the native side.
  Future<void> stop();

  /// Never throws, never prompts. Missing handler / PlatformException /
  /// unknown reply → unavailable.
  Future<NotificationPermissionStatus> notificationPermissionStatus();
}

class MethodChannelListenServicePlatform implements ListenServicePlatform {
  const MethodChannelListenServicePlatform();

  static const MethodChannel channel = MethodChannel(kListenServiceChannelName);

  // No Future.timeout anywhere here: a pending Timer after a widget test ends
  // fails the test. The start deadline lives in MainActivity.

  @override
  Future<bool> start(ListenServiceType type) async {
    try {
      final reply = await channel.invokeMethod<bool>(kListenServiceStart, {
        'type': type.wireName,
      });
      return reply == true;
    } catch (error) {
      logD('listen service start failed: $error');
      return false;
    }
  }

  @override
  Future<void> stop() async {
    try {
      await channel.invokeMethod<void>(kListenServiceStop);
    } catch (error) {
      logD('listen service stop failed: $error');
    }
  }

  @override
  Future<NotificationPermissionStatus> notificationPermissionStatus() async {
    try {
      final reply = await channel.invokeMethod<String>(
        kListenServiceNotificationStatus,
      );
      switch (reply) {
        case 'granted':
          return NotificationPermissionStatus.granted;
        case 'denied':
          return NotificationPermissionStatus.denied;
        default:
          return NotificationPermissionStatus.unavailable;
      }
    } catch (error) {
      logD('listen service notification status failed: $error');
      return NotificationPermissionStatus.unavailable;
    }
  }
}

/// Keeps the native foreground service alive while at least one session owns
/// it. Platform calls go through one serial chain so a stop can never overtake
/// the start it follows.
class ListenServiceController {
  ListenServiceController(this._platform);

  final ListenServicePlatform _platform;
  final Map<Object, ListenServiceType> _owners = <Object, ListenServiceType>{};
  // Created lazily, in the caller's zone. A future born in the constructor
  // would live in whatever zone built the controller (a widget test's setUp
  // runs outside FakeAsync), and its callbacks would never run under pump.
  Future<void>? _tail;

  // Type the platform was last asked to start with; null = nothing started.
  ListenServiceType? _startedType;
  bool _running = false;
  // Bumped when the last owner leaves, so a start reply that arrives after
  // that cannot flip _running back on.
  int _epoch = 0;
  bool _noticeShown = false;

  bool get isHeld => _owners.isNotEmpty;
  bool get isRunning => _running && isHeld;

  Future<T> _enqueue<T>(Future<T> Function() op) {
    final result = (_tail ?? Future<void>.value()).then((_) => op());
    _tail = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  /// Registers [owner] synchronously, before any await, so a dispose() that
  /// runs while the platform call is in flight still finds and stops it.
  Future<bool> start(Object owner, ListenServiceType type) async {
    if (_owners.containsKey(owner)) {
      await _tail;
      return isRunning;
    }
    _owners[owner] = type;
    final effective = effectiveListenServiceType(_owners.values);
    if (effective == _startedType) {
      await _tail;
      return isRunning;
    }
    _startedType = effective;
    final epoch = _epoch;
    var ok = false;
    try {
      ok = await _enqueue(() => _platform.start(effective));
    } catch (error) {
      logD('listen service start threw: $error');
    }
    if (epoch == _epoch) {
      _running = ok;
    }
    diag('fgs.start', {'type': effective.wireName, 'ok': ok});
    return isRunning;
  }

  /// Unregistered owner → no-op. A remaining owner keeps the current type.
  void stop(Object owner) {
    if (_owners.remove(owner) == null) return;
    if (_owners.isNotEmpty) return;
    _running = false;
    _startedType = null;
    _epoch++;
    diag('fgs.stop', {'owner': '$owner'});
    unawaited(_enqueue(_platform.stop));
  }

  /// Reads the status only (no prompt). Never throws.
  Future<NotificationPermissionStatus> notificationPermissionStatus() async {
    try {
      return await _platform.notificationPermissionStatus();
    } catch (error) {
      logD('listen service notification status threw: $error');
      return NotificationPermissionStatus.unavailable;
    }
  }

  /// true at most once per controller lifetime (= app run, plain Provider).
  /// Call only right before actually showing the notice.
  bool claimNotificationNotice(NotificationPermissionStatus status) {
    final due = notificationNoticeDue(
      status: status,
      alreadyShown: _noticeShown,
    );
    if (due) {
      _noticeShown = true;
    }
    return due;
  }
}
