# 기능 PRD: MIC 탭 — 화면이 꺼진 동안 재시도·복구 토스트를 띄우지 않는다 (mic-bg-toast)

작성 2026-11-29. screen-awake(M1, 브랜치 pipeline/screen-awake fcea6f7) 위에 얹는 후속 수정이다. 요구사항 정본은 이 문서다.
`HANDOFF.json` 의 `permanent.mines` 와 코드 규칙은 그대로 적용한다.

## 왜
- MIC 탭은 설계상 화면이 꺼져도 재시도를 멈추지 않는다(park 없음). 그래서 꺼진 동안 `onReconnectAttempt` 토스트
  '연결 끊김. 재연결 시도 중... (n/6)' 가 ScaffoldMessenger 대기열에 쌓이고, 화면을 켜면 한 번에 몰아서 재생된다.
- [실측 2026-11-29, 테스트 기기 SM-A716S] MIC 세션 중 60초 잠금 → 켬: 2.6초·7.7초·11.4초에 (1/6)(2/6)(3/6) 이 차례로 표시.
- [실측 2026-11-29, 위젯 테스트 실험] paused 중 재시도 5회 + onSessionLost → resumed: (1/6)~(5/6) 가 5초 간격으로 뜬 뒤
  25초 시점에야 '세션이 종료되었습니다. 다시 시작해 주세요.' 가 보인다. 이미 끝난 세션에 대해 25초 동안 틀린 상태를 보여준다.
- 토스트는 순간 상태 표시라 그 순간 아무도 못 봤으면 의미가 없다. 복귀 시 필요한 것은 현재 상태 하나이고, 그건 screen-awake 의
  복귀 처리(micResumeAction: 종료 안내 또는 세션 정리)가 이미 맡는다.

## 현재 코드 사실 (pipeline/screen-awake fcea6f7 기준 — 설계 시 재확인할 것)
- `lib/mic_translation_tab.dart`: `_isForeground` 필드(didChangeAppLifecycleState 에서 갱신, isAppForeground = resumed 만 true).
- 같은 파일의 connectWithRetry 호출부: onReconnectAttempt 가 '연결 끊김. 재연결 시도 중... ($attempt/$kWsMaxRetriesMic)' 스낵바,
  onReconnected 가 '연결이 복구되었습니다.' 스낵바를 무조건 띄운다.
- 세션 종료 안내는 비-foreground 일 때 `_pendingEndNotice` 로 보류되었다가 resumed 에서 표시된다 (screen-awake D:293 결정).
- RTMP 탭은 비-foreground 에서 park 하므로 재시도 토스트가 쌓이지 않는다 ([실측] 진단 로그 ws.park retry=0 → 복귀 후 attempts=1).

## 승인된 결정 (사용자 승인 2026-11-29 — 바꾸려면 사람 승인 필요)
1. MIC 탭은 앱이 foreground(resumed) 가 아닐 때 재시도 토스트와 복구 토스트를 **띄우지 않는다**. 쌓아 두었다가 나중에 보여주지도 않는다.
2. 복귀 때 대기열을 비우는 방식(clearSnackBars)은 쓰지 않는다 — 화면이 켜진 상태의 정상 토스트까지 지울 수 있다.
3. 진단 기록(diag: ws.disconnect·ws.reconnect.ok 등)은 화면 상태와 무관하게 그대로 남긴다. 토스트만 막는다.
4. foreground 일 때의 토스트 동작은 지금과 같다.

## 범위 밖
- RTMP 탭 토스트, 토스트 문구, 재시도 예산, 상태 표시줄 개편(3번 항목), 서버 쪽.

## 완료 조건
- 자동: `flutter analyze`·`flutter test` 종료 코드 0, 기존 테스트 삭제·skip·기대값 변경 없음. 새 테스트로 고정:
  - paused 동안 재시도 5회 → onSessionLost → resumed: 복귀 후 처음 보이는 스낵바가 종료 안내다 (재시도 토스트 0개).
  - paused 동안 재시도 후 재연결 성공 → resumed: 재시도·복구 토스트가 보이지 않는다.
  - foreground 에서는 재시도 토스트·복구 토스트가 지금처럼 보인다 (회귀 방지).
  - 비-foreground 중에도 ws_client 의 diag 기록 경로는 바뀌지 않는다.
- 실기기(파이프라인 밖, 런처 세션): 서버 MIC start 가 정상화된 뒤 screen_off_timeout 기본값(600000)에서 MIC 세션 60초 잠금 → 켬,
  첫 스낵바가 종료 안내인지 확인 (screen-awake CHECKLIST D:301 재확인 겸함).
