import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mvp/listen_service.dart';

final listenServiceProvider = Provider<ListenServiceController>(
  (ref) => ListenServiceController(const MethodChannelListenServicePlatform()),
);
