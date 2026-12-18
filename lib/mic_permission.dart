import 'package:flutter/services.dart';
import 'package:mvp/diagnostics.dart';
import 'package:mvp/listen_service.dart' show kListenServiceChannelName;
import 'package:mvp/log.dart';

/// Methods added to the listen_service channel (MainActivity.kt).
const String kMicPermissionRequest = 'micPermissionRequest';
const String kOpenAppSettings = 'openAppSettings';

/// Reply keys (MainActivity.kt must use the same spelling).
const String kReplyCanAskAgainBefore = 'canAskAgainBefore';
const String kReplyDeniedBefore = 'deniedBefore';
const String kReplyStartupRequestedAt = 'startupRequestedAt';
const String kReplyStartupAskedMic = 'startupAskedMic';
const String kReplyStartupResultAt = 'startupResultAt';
const String kReplyStartupResultCount = 'startupResultCount';
const String kReplyStartupHasMic = 'startupHasMic';
const String kReplyStartupGranted = 'startupGranted';
const String kReplyStartupRationale = 'startupRationale';
const String kReplyStartupWroteDenied = 'startupWroteDenied';

/// PRD US-1 / US-2 copy.
const String kMicPermissionNeededMessage =
    'Microphone permission is needed to start translation.';
const String kMicPermissionOffMessage =
    'Microphone permission is off. Allow it in Settings.';
const String kMicPermissionSettingsAction = 'Settings';

enum MicPermissionStatus { granted, denied, permanentlyDenied }

/// Native reply shape (facts only, no policy):
///   {'granted': bool, 'cancelled': bool, 'canAskAgain': bool,
///    'canAskAgainBefore': bool, 'deniedBefore': bool}
/// canAskAgain is the rationale after the request, canAskAgainBefore right
/// before it; deniedBefore is the stored record read before the request.
/// Rules, first match wins:
///   1. reply is a Map and reply['granted'] == true          → granted
///   2. reply is a Map and reply['cancelled'] == true        → denied
///   3. reply is a Map, reply['canAskAgain'] == false and
///      (reply['canAskAgainBefore'] == true or
///       reply['deniedBefore'] == true)                      → permanentlyDenied
///   4. anything else                                        → denied
MicPermissionStatus classifyMicPermissionReply(Object? reply) {
  if (reply is! Map) return MicPermissionStatus.denied;
  if (reply['granted'] == true) return MicPermissionStatus.granted;
  if (reply['cancelled'] == true) return MicPermissionStatus.denied;
  // canAskAgain alone is also false when the first dialog is just dismissed.
  if (reply['canAskAgain'] == false &&
      (reply[kReplyCanAskAgainBefore] == true ||
          reply[kReplyDeniedBefore] == true)) {
    return MicPermissionStatus.permanentlyDenied;
  }
  return MicPermissionStatus.denied;
}

/// Pure. Diag fields for the startup dialog facts carried in [reply].
/// The key order is the order they appear in the diag line.
Map<String, Object?> micStartupDiagFields(Object? reply) {
  final facts = reply is Map ? reply : null;

  String? startup;
  if (facts != null) {
    if (facts[kReplyStartupResultAt] is int) {
      startup = 'result';
    } else if (facts[kReplyStartupRequestedAt] is int) {
      startup = 'noResult';
    } else {
      startup = 'none';
    }
  }

  String? time(String key) {
    final value = facts?[key];
    if (value is! int) return null;
    try {
      return DateTime.fromMillisecondsSinceEpoch(value, isUtc: true)
          .toIso8601String();
    } on ArgumentError {
      // Outside the DateTime range.
      return null;
    }
  }

  int? count(String key) {
    final value = facts?[key];
    return value is int ? value : null;
  }

  bool? flag(String key) {
    final value = facts?[key];
    return value is bool ? value : null;
  }

  return {
    'startup': startup,
    'startupRequestedAt': time(kReplyStartupRequestedAt),
    'startupAskedMic': flag(kReplyStartupAskedMic),
    'startupResultAt': time(kReplyStartupResultAt),
    'startupResultCount': count(kReplyStartupResultCount),
    'startupHasMic': flag(kReplyStartupHasMic),
    'startupGranted': flag(kReplyStartupGranted),
    'startupRationale': flag(kReplyStartupRationale),
    'startupWroteDenied': flag(kReplyStartupWroteDenied),
  };
}

/// What the tab shows for a status.
class MicPermissionNotice {
  const MicPermissionNotice({
    required this.message,
    required this.offerSettings,
  });

  final String message;
  final bool offerSettings;
}

/// null for granted: nothing to show.
MicPermissionNotice? micPermissionNotice(MicPermissionStatus status) {
  switch (status) {
    case MicPermissionStatus.granted:
      return null;
    case MicPermissionStatus.denied:
      return const MicPermissionNotice(
        message: kMicPermissionNeededMessage,
        offerSettings: false,
      );
    case MicPermissionStatus.permanentlyDenied:
      return const MicPermissionNotice(
        message: kMicPermissionOffMessage,
        offerSettings: true,
      );
  }
}

abstract interface class MicPermissionPlatform {
  /// Raw native reply (see classifyMicPermissionReply). May throw.
  Future<Object?> requestMicPermission();

  /// May throw.
  Future<void> openAppSettings();
}

class MethodChannelMicPermissionPlatform implements MicPermissionPlatform {
  const MethodChannelMicPermissionPlatform();

  static const MethodChannel channel = MethodChannel(kListenServiceChannelName);

  // No Future.timeout: see MethodChannelListenServicePlatform.
  @override
  Future<Object?> requestMicPermission() {
    return channel.invokeMethod<Object?>(kMicPermissionRequest);
  }

  @override
  Future<void> openAppSettings() {
    return channel.invokeMethod<void>(kOpenAppSettings);
  }
}

class MicPermissionGate {
  MicPermissionGate(this._platform);

  final MicPermissionPlatform _platform;

  /// Never throws. A failed platform call counts as denied.
  Future<MicPermissionStatus> ensure() async {
    Object? reply;
    try {
      reply = await _platform.requestMicPermission();
    } catch (error) {
      logD('mic permission request failed: $error');
    }

    final status = classifyMicPermissionReply(reply);
    // Nothing is recorded when granted, so that path stays as it was.
    if (status != MicPermissionStatus.granted) {
      final facts = reply is Map ? reply : null;
      diag('mic.permission', {
        'result': status.name,
        'cancelled': facts?['cancelled'],
        'canAskAgain': facts?['canAskAgain'],
        'canAskAgainBefore': facts?[kReplyCanAskAgainBefore],
        'deniedBefore': facts?[kReplyDeniedBefore],
        ...micStartupDiagFields(reply),
      });
    }
    return status;
  }

  /// Never throws.
  Future<void> openAppSettings() async {
    try {
      await _platform.openAppSettings();
    } catch (error) {
      logD('open app settings failed: $error');
    }
  }
}
