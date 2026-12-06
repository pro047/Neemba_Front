import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mvp/screen_awake.dart';

final screenAwakeProvider = Provider<ScreenAwakeController>(
  (ref) => ScreenAwakeController(const MethodChannelScreenAwakePlatform()),
);
