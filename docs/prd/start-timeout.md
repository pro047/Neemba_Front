# 기능 PRD: 세션 시작 요청 타임아웃 + 늦은 응답 세션 정리 (start-timeout)

작성 2026-12-05. 요구사항 정본은 이 문서다. 출처: HANDOFF.json follow_ups[31] (청취자 문제 항목 8).
`HANDOFF.json` 의 `permanent.mines` 와 코드 규칙은 그대로 적용한다.

## 왜
- [실측 2026-11-29, 테스트 기기·prod·URL 탭] 캡티브 포털 Wi-Fi 에서 start POST 가 31.7초 무반응 후 `rtmp.start.fail err=_ClientSocketException`. 그동안 Start 버튼만 돌고 아무 안내가 없다.
- 타임아웃으로 앱이 포기해도 서버는 이미 세션을 만들었을 수 있다. 그 응답이 늦게 도착하면 아무도 stop 하지 않는 고아 세션이 서버에 남는다.

## 현재 코드 사실 (develop 11120aa 기준 — 설계 시 재확인할 것)
- `lib/rest_client.dart:49` URL 탭 `startSession` 의 `http.post` 에 timeout 이 없다. 같은 파일 GET(:19) 5초, stopSession(:97) 10초.
- `lib/mic_client.dart:50-61` MIC 탭 `startMic` 의 `http.post` 에는 `.timeout(10초)` 가 있다. 타임아웃 뒤 원래 POST 가 늦게 완료되면 그 응답(세션)은 버려진다 — 늦은 세션을 stop 하는 경로는 없다(코드 확인).
- 두 함수 모두 `AsyncValue.guard` 가 실패를 AsyncError 로 삼키고, diag `rtmp.start.fail` / `mic.start.fail` 에 `err` 를 남긴다.
- 실패 안내: `lib/rtmp_translation_tab.dart:183`, `lib/mic_translation_tab.dart:474` 모두 SnackBar `'create session failed'`.
- 고아 세션 정리 경로가 이미 있다: `_stopOrphanSession` (rtmp_translation_tab.dart:240, diag `rtmp.orphan.stop`), MIC 쪽 (mic_translation_tab.dart:272, diag `mic.orphan.stop`). 지금은 "POST 중 위젯 dispose" 경우만 다룬다.
- `http` 는 최상위 함수(`http.post`)로 호출된다. 테스트에서 바꿔 끼울 주입 지점은 아직 없다.

## 승인된 결정 (사용자 승인 2026-12-05 — 바꾸려면 사람 승인 필요)
1. URL 탭 세션 시작 요청 타임아웃 = **10초** (MIC 시작·stop 과 같은 값).
2. **두 탭 모두** 범위다 (URL 탭 + MIC 탭).
3. 시간 초과로 실패하면 SnackBar 에 **시간 초과 전용 영어 문구** `Server is not responding. Please try again.` 를 보인다. 시간 초과가 아닌 시작 실패는 지금처럼 `create session failed` 그대로다. UI 문구는 영어다.
4. 타임아웃 뒤 원래 POST 가 늦게 성공해 세션을 돌려주면, 앱은 그 세션을 화면에 붙이지 않고 **stop 요청을 보내 정리**한다. 정리 기록은 diag 로 남긴다(이벤트명은 설계에서 정한다).
5. 패키지 추가 없음. pubspec 의존성 추가 금지(`http` 패키지 안의 기능은 사용 가능).

## 범위 밖
- 재시도 정책·연결 상태 표시·서버·iOS. 다른 실패 원인별 문구 분리(follow_ups[18]).

## 완료 조건
- 자동: `flutter analyze`·`flutter test` 종료 코드 0, 기존 테스트 삭제·skip·기대값 변경 없음. 새 테스트로 고정:
  - 두 탭: 응답하지 않는 서버로 Start 를 누르면 10초 뒤 실패로 끝나고 Start 버튼이 풀리며 `Server is not responding. Please try again.` 가 보인다. 화면은 세션 진행 상태로 바뀌지 않는다.
  - 두 탭: 시간 초과가 아닌 실패(예: 5xx·연결 거부)는 `create session failed` 그대로다.
  - 두 탭: 타임아웃 뒤 POST 가 세션을 담아 늦게 성공하면 그 세션 id 로 stop 요청이 정확히 1번 나간다. 늦은 응답이 실패면 stop 은 나가지 않는다.
  - URL 탭 정상 응답(10초 이내)은 지금과 동작이 같다.
- 실기기(파이프라인 밖, 런처 세션 — 테스트 기기 SM-A716S): 캡티브 포털 또는 응답 없는 HOST 로 URL 탭 Start → 약 10초에 전용 문구 표시, diag `rtmp.start.fail` 의 ms 가 약 10000.

## 실물 확인 결과 (2026-12-05, 테스트 기기 SM-A716S, pipeline/start-timeout e9e1182)
- 1·2 시간 초과 [실측]: 응답 없는 서버(맥 8080 accept 후 무응답, adb reverse, ENV=dev debug) — `rtmp.start.fail ms=10030`·`ms=10005`, `mic.start.fail ms=10006`, 모두 `err=TimeoutException … start request timed out`. 두 탭 모두 `Server is not responding. Please try again.` 표시(사용자 확인).
- 3 일반 실패 [실측]: 같은 빌드에서 서버를 내림(연결 거부) — `rtmp.start.fail ms=38 err=ClientException`, `mic.start.fail ms=29 err=ClientException`. 시간 초과로 분류되지 않음.
- 5 정상 경로 [실측]: ENV=prod debug — `rtmp.start.ok ms=2840` 후 35초 유지·`rtmp.stop.ok`, `mic.start.ok ms=2669` 후 29초 유지·`mic.stop.ok`. `*.start.late.stop` 0건, Stop 전 정리 이벤트 0건.
- 4 늦은 stop 의 서버 측 세션 삭제: 미확인 (사용자 결정 2026-12-05 — 재현 수단 없음).
- 발견(범위 밖): URL 탭은 Start 대기 중 로딩 표시가 없다(버튼 비활성화만) — HANDOFF.json follow_ups 로 이동.
