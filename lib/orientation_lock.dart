import 'package:flutter/services.dart';
import 'package:mvp/log.dart';

/// Locks the app to portrait-up. Never throws: a platform failure is logged
/// with logD and swallowed so app start-up is not blocked.
Future<void> lockPortrait() async {
  try {
    await SystemChrome.setPreferredOrientations(const [
      DeviceOrientation.portraitUp,
    ]);
  } catch (error) {
    logD('orientation lock failed: $error');
  }
}
