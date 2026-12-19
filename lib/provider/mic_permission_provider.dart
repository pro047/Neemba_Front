import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mvp/mic_permission.dart';

final micPermissionProvider = Provider<MicPermissionGate>(
  (ref) => MicPermissionGate(const MethodChannelMicPermissionPlatform()),
);
