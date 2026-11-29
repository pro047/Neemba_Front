import 'dart:async';
import 'dart:ui' show AppLifecycleState;

import 'package:flutter/services.dart';
import 'package:mvp/diagnostics.dart';
import 'package:mvp/log.dart';

/// Channel name shared with MainActivity.kt.
const String kScreenAwakeChannelName = 'app.neemba.translation/screen_awake';
const String kScreenAwakeEnable = 'enable';
const String kScreenAwakeDisable = 'disable';

/// Only `resumed` (and the not-yet-known null state, which is what widget
/// tests start with) count as foreground.
bool isAppForeground(AppLifecycleState? state) =>
    state == null || state == AppLifecycleState.resumed;

abstract interface class ScreenAwakePlatform {
  /// Never throws. Failures (no handler on iOS / in tests) are logged with logD.
  Future<void> setKeepScreenOn(bool on);
}

class MethodChannelScreenAwakePlatform implements ScreenAwakePlatform {
  const MethodChannelScreenAwakePlatform();

  static const MethodChannel channel = MethodChannel(kScreenAwakeChannelName);

  @override
  Future<void> setKeepScreenOn(bool on) async {
    try {
      await channel.invokeMethod<void>(
        on ? kScreenAwakeEnable : kScreenAwakeDisable,
      );
    } catch (error) {
      logD('screen awake ${on ? 'enable' : 'disable'} failed: $error');
    }
  }
}

/// Keeps the screen on while at least one owner holds it. The platform is
/// only told about the empty-to-held and held-to-empty transitions.
class ScreenAwakeController {
  ScreenAwakeController(this._platform);

  final ScreenAwakePlatform _platform;
  final Set<Object> _owners = <Object>{};

  bool get isHeld => _owners.isNotEmpty;

  /// First holder turns the flag on. Re-holding by the same owner is a no-op.
  void hold(Object owner) {
    final wasEmpty = _owners.isEmpty;
    if (!_owners.add(owner)) return;
    if (!wasEmpty) return;
    diag('screen.awake', {'on': true, 'owner': '$owner'});
    unawaited(_platform.setKeepScreenOn(true));
  }

  /// Last release turns it off. Releasing an owner that holds nothing is a no-op.
  void release(Object owner) {
    if (!_owners.remove(owner)) return;
    if (_owners.isNotEmpty) return;
    diag('screen.awake', {'on': false, 'owner': '$owner'});
    unawaited(_platform.setKeepScreenOn(false));
  }
}
