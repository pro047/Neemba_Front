import 'dart:typed_data';

import 'package:flutter_audio_capture/flutter_audio_capture.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mvp/audio_capture_service.dart';

class _RecordingPlugin extends FlutterAudioCapture {
  Duration? firstDataTimeout;

  @override
  Future<void> start(
    void Function(Float32List) listener,
    Function onError, {
    int sampleRate = 44100,
    int bufferSize = 5000,
    int androidAudioSource = ANDROID_AUDIOSRC_DEFAULT,
    Duration firstDataTimeout = const Duration(seconds: 1),
    bool waitForFirstDataOnAndroid = true,
    bool waitForFirstDataOnIOS = false,
  }) async {
    this.firstDataTimeout = firstDataTimeout;
  }
}

void main() {
  test('첫 오디오 프레임을 플러그인 기본값 1초가 아니라 5초까지 기다려야 한다', () async {
    final plugin = _RecordingPlugin();

    await AudioCaptureService(plugin).startCapture((_) {});

    expect(plugin.firstDataTimeout, const Duration(seconds: 5));
  });
}
