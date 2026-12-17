import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/services.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:mvp/api_config.dart';
import 'package:mvp/mic_server_tts_service.dart';
import 'package:mvp/diagnostics.dart';

/// Holds the synthesize response until the test releases it, which is how the
/// window between "request sent" and "audio in hand" is made controllable.
class _HeldClient extends http.BaseClient {
  final Completer<void> release = Completer<void>();
  int requests = 0;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    requests++;
    await release.future;
    final body = jsonEncode({
      // Any decodable base64; the bytes are never played in these tests.
      'audioContent': base64Encode(const [1, 2, 3]),
      'usedFallback': false,
    });
    return http.StreamedResponse(
      Stream.value(utf8.encode(body)),
      200,
      headers: {'content-type': 'application/json'},
    );
  }
}

void main() {
  late _HeldClient client;
  final played = <String>[];

  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    // Hermetic: ApiConfig.local() reads dotenv, and a real .env would tie the
    // test to the machine. Port 1 guarantees nothing is reachable.
    dotenv.loadFromString(envString: 'HOST=http://127.0.0.1:1');

    // AudioPlayer talks to the audioplayers plugin from its constructor.
    // Unmocked it throws asynchronously, after the test body ends, which fails
    // whichever test happens to be running then.
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    for (final name in const [
      'xyz.luan/audioplayers.global',
      'xyz.luan/audioplayers',
    ]) {
      messenger.setMockMethodCallHandler(MethodChannel(name), (call) async {
        // Recording the calls is what lets the test assert that nothing was
        // handed to the player after stop().
        played.add(call.method);
        return null;
      });
    }
  });

  setUp(() {
    client = _HeldClient();
    played.clear();
  });

  test('stop() keeps an in-flight synthesize from ever reaching the player',
      () async {
    // The failure this guards: stop() cleared the queue and interrupted
    // playback but left _playbackGeneration untouched, so a POST already in
    // flight passed its currency check on return and played a subtitle the
    // user had just cleared — audible even after the tab was gone.
    final service = MicServerTtsService(ApiConfig.local(), httpClient: client);
    await service.enqueue('안녕하세요', language: 'ko-KR');

    // The request is out and the drain loop is parked on it.
    await Future<void>.delayed(Duration.zero);
    expect(client.requests, 1);

    await service.stop();
    // Everything from here on is what the drain loop does with a response that
    // arrived too late. Asserting on an empty list rather than on a method name
    // is deliberate: AudioPlayer.play() is several channel calls under other
    // names (setSourceBytes, resume), so naming one would pass no matter what.
    played.clear();
    client.release.complete();
    // Long enough for the drain loop to resume and decide what to do.
    await Future<void>.delayed(const Duration(milliseconds: 50));

    expect(
      played,
      isEmpty,
      reason: 'a cleared subtitle must never reach the player at all',
    );
  });

  test('stop() leaves the service usable', () async {
    // The difference from dispose(): _closed stays false, so the next subtitle
    // still gets spoken. Clearing the screen is not the end of the session.
    final service = MicServerTtsService(ApiConfig.local(), httpClient: client);
    await service.stop();
    await service.enqueue('다음 문장', language: 'ko-KR');
    await Future<void>.delayed(Duration.zero);

    expect(client.requests, 1);
  });

  group('AC-10 speakingIndexListenable', () {
    late _FakePlayer player;
    late MicServerTtsService service;
    late List<int?> seen;

    setUp(() {
      player = _FakePlayer();
      service = MicServerTtsService(
        ApiConfig.local(),
        httpClient: client,
        player: player,
      );
      seen = <int?>[];
      service.speakingIndexListenable.addListener(
        () => seen.add(service.speakingIndexListenable.value),
      );
    });

    test('AC-10 speakAt 은 합성 대기 중에 인덱스를 알리고 stop() 은 null 을 한 번만 알린다',
        () async {
      unawaited(service.speakAt(3, 'x', language: 'en-US'));
      await _turns();

      expect(seen, [3]);
      expect(service.currentSpeakingIndex, 3);
      expect(service.speakingIndexListenable.value, 3);

      await service.stop();
      expect(seen, [3, null]);
      expect(service.currentSpeakingIndex, isNull);

      // Same value: ValueNotifier does not notify again.
      await service.stop();
      expect(seen, [3, null]);

      client.release.complete();
      await _turns();
      expect(seen, [3, null], reason: '정지된 줄의 늦은 응답은 인덱스를 다시 바꾸지 않는다');
      expect(player.calls, isNot(contains('play')));
    });

    test('AC-10 재생 완료 이벤트가 오면 speakAt 이 끝나고 null 을 알린다', () async {
      final speaking = service.speakAt(5, 'x', language: 'en-US');
      await _turns();
      expect(seen, [5]);

      client.release.complete();
      await _turns();
      expect(player.calls, contains('play'));
      expect(seen, [5], reason: '재생 중에는 인덱스가 유지된다');

      player.complete.add(null);
      expect(await speaking, isFalse);
      expect(seen, [5, null]);
      expect(service.currentSpeakingIndex, isNull);
    });

    // Boundary: re-tapping the playing line is a stop — exactly one null, not
    // one from stop() and another from speakAt's own reset.
    test('AC-10 경계 같은 인덱스 재탭은 null 을 한 번만 알리고 false 를 돌려준다', () async {
      unawaited(service.speakAt(2, 'x', language: 'en-US'));
      await _turns();

      expect(await service.speakAt(2, 'x', language: 'en-US'), isFalse);
      expect(seen, [2, null]);

      client.release.complete();
      await _turns();
      expect(seen, [2, null]);
    });

    // Boundary: switching lines while the first is still synthesizing. The
    // first line's late answer must not reset the second line's index.
    test('AC-10 경계 다른 인덱스로 옮기면 새 인덱스를 알리고 이전 요청의 늦은 응답은 무시된다',
        () async {
      unawaited(service.speakAt(1, 'a', language: 'en-US'));
      await _turns();
      final second = service.speakAt(2, 'b', language: 'en-US');
      await _turns();
      expect(seen, [1, 2]);

      client.release.complete();
      await _turns();
      expect(seen, [1, 2]);
      expect(service.currentSpeakingIndex, 2);
      expect(player.calls.where((c) => c == 'play'), hasLength(1));

      player.complete.add(null);
      expect(await second, isFalse);
      expect(seen, [1, 2, null]);
    });

    // Boundary: the auto-read drain resets the index in its finally even when
    // nothing was being shown; that write must not notify a null twice.
    test('AC-10 경계 자동 읽기만 돌면 인덱스 알림이 없다', () async {
      await service.enqueue('auto', language: 'en-US');
      await _turns();
      client.release.complete();
      await _turns();
      player.complete.add(null);
      await _turns();

      expect(player.calls, contains('play'));
      expect(seen, isEmpty);
      expect(service.currentSpeakingIndex, isNull);
    });
  });

  group('tts.fallback diag', () {
    late Directory dir;
    late _FakePlayer player;
    late MicServerTtsService service;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('mic_server_tts_fallback');
      installDiagnostics(Diagnostics(directory: dir));
      player = _FakePlayer();
      service = MicServerTtsService(
        ApiConfig.local(),
        httpClient: _FallbackClient(),
        player: player,
      );
    });

    tearDown(() async {
      resetDiagnostics();
      await dir.delete(recursive: true);
    });

    test('자동 읽기에서 서버가 대체 합성하면 via=auto 로 한 줄 남긴다', () async {
      await service.enqueue('Habari', language: 'sw-KE');
      await _turns();

      final lines = (await diagnostics!.readAll())
          .split('\n')
          .where((l) => l.contains('tts.fallback'))
          .toList();
      expect(lines, hasLength(1));
      expect(lines.single, contains('requested=sw-KE'));
      expect(lines.single, contains('fallback=en-US'));
      expect(lines.single, contains('via=auto'));

      player.complete.add(null);
      await _turns();
    });

    test('줄 탭 재생에서 서버가 대체 합성하면 via=tap 으로 한 줄 남긴다', () async {
      final done = service.speakAt(0, 'Habari', language: 'sw-KE');
      await _turns();
      player.complete.add(null);
      expect(await done, isTrue);

      final lines = (await diagnostics!.readAll())
          .split('\n')
          .where((l) => l.contains('tts.fallback'))
          .toList();
      expect(lines, hasLength(1));
      expect(lines.single, contains('requested=sw-KE'));
      expect(lines.single, contains('via=tap'));
    });
  });
}

/// A few event-loop turns: enough for the held response, the decode and the
/// player calls to run, without leaning on wall-clock time.
Future<void> _turns() async {
  for (var i = 0; i < 5; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}


/// Answers every synthesize at once, as a server that fell back to English.
class _FallbackClient extends http.BaseClient {
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final body = jsonEncode({
      'audioContent': base64Encode(const [1, 2, 3]),
      'usedFallback': true,
    });
    return http.StreamedResponse(
      Stream.value(utf8.encode(body)),
      200,
      headers: {'content-type': 'application/json'},
    );
  }
}

/// Stands in for AudioPlayer without running its constructor (platform
/// channels, `prepared` wait). Playback ends only when the test adds to
/// [complete].
class _FakePlayer extends Fake implements AudioPlayer {
  final StreamController<void> complete = StreamController<void>.broadcast();
  final List<String> calls = <String>[];

  @override
  Stream<void> get onPlayerComplete => complete.stream;

  @override
  Future<void> play(
    Source source, {
    double? volume,
    double? balance,
    AudioContext? ctx,
    Duration? position,
    PlayerMode? mode,
  }) async {
    calls.add('play');
  }

  @override
  Future<void> stop() async {
    calls.add('stop');
  }

  @override
  Future<void> dispose() async {
    calls.add('dispose');
  }
}
