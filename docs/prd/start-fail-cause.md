# PRD: 세션 시작 실패 원인별 문구 (start-fail-cause)

작성일: 2026-12-12 · 출처: HANDOFF.json planned_stream B (follow_ups[18]) · 선행 PRD: [start-timeout.md](start-timeout.md)
`HANDOFF.json` 의 `permanent.mines` 와 코드 규칙(lib/ 에는 logD·diag 만, print·debugPrint 금지)은 그대로 적용한다.

## 1. 개요
두 탭(URL·MIC)에서 Start 가 실패하면 시간 초과를 뺀 모든 원인에 `create session failed` 한 줄만 뜬다. 청취자는 자기 네트워크 문제인지 서버 문제인지 알 수 없다. 이 기능은 실패 원인을 오프라인 / 서버에 닿지 못함 / 서버 오류 응답으로 나눠, 원인마다 다른 문구를 보여준다.

## 2. 목표
- 기기가 오프라인이면 청취자가 자기 네트워크를 켜야 한다는 것을 문구로 안다.
- 서버 쪽 원인(닿지 못함·오류 응답)일 때는 청취자가 자기 Wi-Fi 를 의심하지 않는다.
- 서버 오류 응답의 상태 코드는 화면에 보이지 않고 진단 기록(diag)에 남는다.

## 3. 사용자 스토리

### US-1: 원인별 시작 실패 안내
**설명:** 청취자로서, Start 가 실패했을 때 무엇이 문제인지 알고 싶다. 내가 고칠 수 있는 문제(네트워크 꺼짐)인지, 기다려야 하는 문제(서버)인지에 따라 할 일이 다르기 때문이다.
**수용 기준:** (두 탭 각각)
- [ ] 기기에 사용 가능한 네트워크가 없는 상태에서 시작 요청이 연결 실패로 끝나면 SnackBar 에 `You're offline. Check your internet connection and try again.` 가 보인다 — 확인: 테스트 + 수동(실기기 비행기 모드)
- [ ] 기기에 네트워크가 있는데 시작 요청이 연결 실패(연결 거부·DNS 실패 등)로 끝나면 `Couldn't reach the server. Please try again later.` 가 보인다 — 확인: 테스트 + 수동(실기기, 서버 내림)
- [ ] 네트워크 상태 확인 자체가 실패하거나 상한 시간 안에 답하지 않으면, 연결 실패는 "온라인"으로 간주해 `Couldn't reach the server. Please try again later.` 가 보인다 — 확인: 테스트
- [ ] 서버가 4xx 또는 5xx 로 응답하면 `The server couldn't start the session. Please try again later.` 가 보이고, 화면 문구에 상태 코드 숫자는 없다 — 확인: 테스트 + 수동(실기기, 500 을 돌려주는 서버)
- [ ] 서버가 4xx/5xx 로 응답하면 diag `rtmp.start.fail`(URL 탭)·`mic.start.fail`(MIC 탭) 기록에 그 상태 코드 숫자가 남는다 — 확인: 테스트 + 수동(진단 기록 파일)
- [ ] 시간 초과는 지금처럼 `Server is not responding. Please try again.` 이다 — 확인: 기존 테스트 그대로 통과
- [ ] 2xx 응답인데 본문을 해석할 수 없는 등, 위에 해당하지 않는 실패는 지금처럼 `create session failed` 이다 — 확인: 테스트
- [ ] 어느 실패든 Start 버튼이 다시 눌릴 수 있게 풀리고, 화면은 세션 진행 상태로 바뀌지 않는다 — 확인: 테스트
- [ ] 정상 응답(10초 이내 2xx + 올바른 본문)은 지금과 동작이 같다 — 확인: 기존 테스트 그대로 통과 + 수동(ENV=prod 정상 시작)

**실패 시:**
- 시간 초과 뒤 늦게 도착한 응답이 4xx/5xx 면 stop 요청은 나가지 않는다 (start-timeout 결정 4 의 "늦은 응답이 실패면 stop 없음" 유지).

## 4. 기능 요구사항
- FR-1: 시작 요청의 응답 상태 코드가 2xx 가 아니면 시스템은 이를 시작 실패로 처리해야 한다 (본문 해석을 시도해 성공으로 보지 않는다).
- FR-2: 시작 실패 문구는 아래 우선순위로 하나를 고른다: 시간 초과 → 서버 오류 응답(4xx/5xx) → 연결 실패(오프라인 / 서버에 닿지 못함) → 그 밖.
- FR-3: 연결 실패일 때만 시스템은 기기의 네트워크 연결 상태를 확인한다. "연결 없음"이 확실할 때만 오프라인 문구를 고른다.
- FR-4: 네트워크 연결 상태 확인에는 `connectivity_plus` 패키지를 쓴다 (사용자 결정 2026-12-12). 그 밖의 의존성은 추가하지 않는다.
- FR-5: 상태 코드 숫자는 diag 기록에만 남기고 사용자 화면에는 보이지 않는다.
- FR-6: UI 문구는 영어다 (start-timeout 결정 3 계승).

## 5. 엣지 정책
- 오류: 네트워크 상태 확인이 예외를 던지면 "온라인"으로 간주한다 (US-1 세 번째 기준).
- 시간 초과: start-timeout 의 10초 예산과 문구를 그대로 쓴다. 캡티브 포털처럼 매달리는 연결은 이 경로로 간다 (실측 31.7초 매달림, 2026-11-29).
- 기존 데이터: 기존 테스트 중 "5xx·연결 거부 → `create session failed`" 를 단언하는 것들(`test/mic_start_timeout_test.dart` AC-14, `test/rtmp_start_timeout_test.dart` AC-9, `test/start_request_test.dart:67-75`)은 이 PRD 로 동작이 바뀐다. 기대값 변경 근거는 이 PRD 의 US-1 이다. 시간 초과·늦은 응답 정리에 관한 단언은 바꾸지 않는다.

## 6. 하지 않는 것
- `lib/rtmp_translation_tab.dart:290` 의 한국어 문구(세션 생성 뒤 첫 WebSocket 연결 실패) — 범위 밖 (사용자 결정 2026-12-12).
- 4xx 와 5xx 를 서로 다른 문구로 나누는 것, 화면에 상태 코드를 보이는 것.
- 재시도 정책·연결 상태 표시(link-status)·서버 변경.
- iOS 실기기 확인 (빌드만).

## 7. 기술적 고려
- [코드 확인 2026-12-12] 두 탭의 문구는 한 함수 `startFailureMessage`(`lib/start_request.dart:14`)를 거친다 — 호출: `lib/rtmp_translation_tab.dart:188`, `lib/mic_translation_tab.dart:476`.
- [코드 확인 2026-12-12] `_postStart` 는 상태 코드를 보지 않고 `jsonDecode` 한다 (`lib/rest_client.dart:93-101`, `lib/mic_client.dart` 의 같은 이름 함수).
- [코드 확인 2026-12-12] 실패 기록은 `AsyncValue.guard` 뒤 `diag('*.start.fail', {'err': describeError(...)})` 한 곳이다 (`lib/rest_client.dart:67-74`, `lib/mic_client.dart:79-86`). `describeError` 는 허용된 타입만 메시지를 남긴다 (`lib/diagnostics.dart:553`).
- [코드 확인] http 1.6.0 소스의 `_ClientSocketException` 은 `ClientException` 을 상속하고 `SocketException` 을 implements 한다 (`io_client.dart:27`). 잠긴 버전은 1.5.0 — 같은지 미확인.
- [실측 2026-12-12] `connectivity_plus` pub.dev 최신 7.3.2, `flutter >=3.7.0`. Android 권한 병합·iOS 15 호환은 미확인 — 설계에서 확인.
- [실측 2026-12-05] 연결 거부는 `err=ClientException`, 약 30~40ms 로 끝난다 (start-timeout 실물 확인 3).
- 테스트에서 네트워크 상태를 바꿔 끼울 주입 지점이 필요하다 (http 는 이미 테스트에서 바꿔 끼운다).

## 8. 성공 지표
- 실기기(테스트 기기 SM-A716S, 청취자 증거 아님)에서 비행기 모드·서버 내림·500 응답 세 경우가 각각 다른 문구로 보이고, 500 경우 diag 에 상태 코드가 남는다.

## 9. 승인된 결정 (설계 게이트, 사용자 답 2026-12-12 — 바꾸려면 사람 승인 필요)
- 네트워크 상태 확인의 대기 상한은 **1초**다. 상한 안에 답이 없거나 예외면 "온라인"으로 간주한다 (US-1 세 번째 기준). — 설계 D:229 예
- diag `rtmp.start.fail`·`mic.start.fail` 에 연결 실패 판정 결과를 `net` 필드(`offline`·`online`·`unknown`)로 남긴다. — 설계 D:230 예
