# PRD: MIC Start 마이크 권한 확인 (mic-permission)

작성일: 2026-12-16 · 출처: HANDOFF.json planned_stream F (follow_ups[3]) · 재현 기록: F.result (2026-12-16 실측)
`HANDOFF.json` 의 `permanent.mines` 와 코드 규칙(lib/ 에는 logD·diag 만, print·debugPrint 금지)은 그대로 적용한다.

## 1. 개요
마이크 권한이 없는 상태에서 MIC 탭 Start 를 누르면 앱이 크래시로 꺼진다. 서버 세션은 이미 만들어진 뒤라 Stop 없이 남는다. 이 기능은 Start 를 누르면 서버 세션을 만들기 전에 마이크 권한을 확인하고, 없으면 시스템 권한 창을 다시 띄우며, 끝내 권한이 없으면 세션을 만들지 않고 안내한다.

재현 (실측 2026-12-16, 테스트 기기 SM-A716S, 9960a9c debug ENV=prod): 권한 거부 → MIC Start → `mic.start.ok`(prod 세션 생성) → 업링크 WebSocket 연결 → 28ms 뒤 `FATAL EXCEPTION: Thread-5 java.lang.UnsupportedOperationException: Cannot create AudioRecord at com.ymd.flutter_audio_capture.AudioCaptureStreamHandler.record(AudioCaptureStreamHandler.kt:125)` → 프로세스 사망. 화면 안내 없음.

## 2. 목표
- 마이크 권한이 없을 때 MIC Start 를 눌러도 앱이 꺼지지 않는다.
- 권한이 없으면 서버 세션 생성 요청이 나가지 않는다.
- 청취자가 앱 안에서 권한을 다시 줄 수 있다 — 권한 창으로, 그것이 막혔으면 설정 화면으로.

## 3. 사용자 스토리

### US-1: Start 때 권한 재요청과 거부 안내
**설명:** 청취자로서, 첫 실행 때 마이크 권한을 거부했더라도 MIC Start 를 누르면 다시 허용할 기회를 얻고 싶다. 실수로 거부했다고 앱이 꺼지거나 설정 앱을 찾아 헤매면 예배 중에 통역을 못 듣기 때문이다.
**수용 기준:**
- [ ] 마이크 권한이 있으면 Start 는 지금과 동작이 같고, 권한 창은 뜨지 않는다 — 확인: 기존 테스트 그대로 통과 + 테스트
- [ ] 권한이 없고 아직 다시 물을 수 있는 상태에서 Start 를 누르면, 서버 세션 생성 요청보다 먼저 시스템 권한 창이 뜬다 — 확인: 테스트 + 수동(실기기)
- [ ] 그 권한 창에서 허용하면 같은 Start 가 이어서 세션을 시작한다 (Start 를 다시 누를 필요 없음) — 확인: 테스트 + 수동(실기기)
- [ ] 그 권한 창에서 거부하면 SnackBar 에 `Microphone permission is needed to start translation.` 가 보이고, 이 SnackBar 에는 설정 열기 버튼이 없다 — 확인: 테스트 + 수동(실기기)
- [ ] 권한이 거부로 끝나면 서버 세션 생성 요청은 0회이고, 마이크 캡처는 시작되지 않으며, 앱은 꺼지지 않는다 — 확인: 테스트 + 수동(실기기: logcat `FATAL` 0건, diag `mic.start.ok` 0건)
- [ ] 권한이 거부로 끝나면 Start 버튼이 다시 눌릴 수 있게 풀리고, 화면은 세션 진행 상태로 바뀌지 않는다 — 확인: 테스트

### US-2: 다시 묻지 않기 상태에서 설정으로 안내
**설명:** 청취자로서, 권한 창이 더 이상 뜨지 않는 상태에서도 앱이 어디서 권한을 켜는지 알려주길 원한다. Android 는 두 번 거부하면 권한 창을 띄우지 않으므로, 앱이 안내하지 않으면 방법이 없기 때문이다.
**수용 기준:**
- [ ] 권한이 없고 다시 묻지 않기 상태에서 Start 를 누르면, 권한 창 없이 SnackBar 에 `Microphone permission is off. Allow it in Settings.` 와 `Settings` 액션 버튼이 보인다 — 확인: 테스트 + 수동(실기기)
- [ ] `Settings` 버튼을 누르면 Android 의 이 앱 설정 화면(app.neemba.translation 앱 정보)이 열린다 — 확인: 수동(실기기)
- [ ] 이 경우에도 서버 세션 생성 요청은 0회이고, 앱은 꺼지지 않는다 — 확인: 테스트 + 수동(실기기: logcat `FATAL` 0건, diag `mic.start.ok` 0건)
- [ ] 설정에서 권한을 허용하고 앱으로 돌아오면 화면은 대기 상태 그대로이고 세션은 자동으로 시작되지 않는다. 이어서 Start 를 누르면 권한 창 없이 세션이 시작된다 — 확인: 수동(실기기)

## 4. 기능 요구사항
- FR-1: MIC 탭 Start 는 서버 세션 생성 요청 전에 마이크 권한을 확인해야 한다.
- FR-2: 권한이 없으면 시스템은 권한을 다시 요청해야 한다. 요청 결과가 허용이면 같은 Start 흐름을 이어간다.
- FR-3: 요청 결과가 거부면 시스템은 "한 번 거부(다음에 다시 물을 수 있음)"와 "다시 묻지 않기"를 구분해, US-1 과 US-2 의 서로 다른 안내를 보여야 한다.
- FR-4: 권한 확인·요청은 기존 네이티브 MethodChannel 에 메서드를 추가해 구현한다 (사용자 결정 2026-12-16, 선례 `MainActivity.kt:59` notificationPermissionStatus). 새 의존성은 추가하지 않는다.
- FR-5: UI 문구는 영어다 (사용자 결정 2026-12-16 — Start 실패 문구 관례 `lib/start_request.dart:15-23` 와 맞춘다).
- FR-6: 설정 열기 버튼은 SnackBar 액션이다 (사용자 결정 2026-12-16). 대화상자는 쓰지 않는다.
- FR-7: 앱이 설정 화면에서 돌아왔을 때 시스템은 세션을 자동으로 시작하지 않는다 (사용자 결정 2026-12-16).

## 5. 엣지 정책
- 권한 거부: US-1·US-2 가 정본이다.
- 오류: 권한 확인·요청 채널 호출이 예외를 던지면 권한 없음으로 간주하고 US-1 의 거부 안내를 보인다. 세션 생성 요청은 나가지 않는다.
- 탭 이동: 권한 창이 떠 있는 동안 탭을 옮겨 MIC 탭이 dispose 되면, 권한 결과가 돌아와도 세션 생성 요청은 나가지 않는다.
- 기존 데이터: 기존 MIC 탭 테스트의 기대값은 바뀌지 않는다. 권한 채널이 "허용"을 돌려주는 가짜가 추가될 뿐이다.

## 6. 하지 않는 것
- 앱 시작 시 권한 요청(`MainActivity.kt:24-33`)을 바꾸거나 없애는 것.
- 세션 도중 권한이 회수되는 경우 (Android 는 이때 앱 프로세스를 종료한다 — 이 기능 범위 밖).
- 플러그인(`flutter_audio_capture`) 내부 예외 처리 수정.
- URL 탭 (마이크를 쓰지 않는다).
- iOS — 검증 수단이 없다 (Simulator·iOS 기기 없음, machine_state.ios_simulator).
- 느린 업링크 버퍼 (planned_stream F 의 다른 항목, 미측정).
- 이미 남은 서버 세션 정리, 서버 변경.

## 7. 기술적 고려
- [코드 확인 2026-12-16] Start 순서: `micClient.startMic`(`lib/mic_translation_tab.dart:457`) → `nodeWs.connect` → `audioCapture.startCapture`(`:511`). 크래시는 마지막 단계에서 나므로 세션이 남는다.
- [코드 확인 2026-12-16] `lib/` 에 RECORD_AUDIO 확인 0건. 앱 시작 시 `MainActivity.kt:24-33` 에서 한 번 요청하고 결과는 보지 않는다.
- [코드 확인 2026-12-16] `MainActivity.kt:71-77` 은 FGS 시작 때 RECORD_AUDIO 를 확인해 false 를 돌려준다 — Start 흐름은 이 값과 무관하게 진행한다.
- [실측 2026-12-16] 예외는 플러그인 네이티브 스레드(`Thread-5`)에서 처리되지 않아 프로세스를 죽였다. Dart 의 try/catch 로는 막을 수 없다.
- [실측 2026-12-16] 두 번째 거부 뒤 권한 플래그에 `USER_FIXED` 가 붙었다 (다시 묻지 않기).
- "한 번 거부"와 "다시 묻지 않기" 구분 방법은 Android 공식 문서로 설계에서 확인한다.
- 실기기 확인은 테스트 기기 R3CN500J1JZ (테스트 전용, 청취자 증거 아님) 에서 `pm revoke` 로 권한을 회수해 한다. 확인 뒤 권한을 원래대로 되돌린다.

## 8. 성공 지표
- 실기기에서 오늘(2026-12-16)과 같은 재현 절차(권한 거부 → MIC Start)를 거쳐도 logcat `FATAL` 0건, diag `mic.start.ok` 0건이고, 안내 SnackBar 가 보인다.

## 9. 결정 필요
- US-1·US-2 의 영어 문구(`Microphone permission is needed to start translation.`, `Microphone permission is off. Allow it in Settings.`, `Settings`)로 확정할까? — 아니오면 설계 단계에서 문구를 다시 정한다
- 권한 거부로 Start 가 멈춘 것을 diag 에 기록할까? — 아니오면 실기기 확인은 logcat 과 화면 캡처로만 한다

## 10. 승인된 결정 (설계 게이트, 사용자 답 2026-12-16 — 바꾸려면 사람 승인 필요)
- 권한 안내 문구는 `Microphone permission is needed to start translation.` / `Microphone permission is off. Allow it in Settings.` / 버튼 `Settings` 로 확정한다. — 설계 D:274 예
- 권한이 없어 Start 가 멈춘 것을 diag 에 `mic.permission result=… cancelled=… canAskAgain=…` 한 줄로 기록한다. — 설계 D:275 예
- 권한 창이 결과 없이 닫혀 Android 가 빈 결과(요청 취소)를 돌려주면 '한 번 거부'로 보고 설정 버튼 없는 안내(`Microphone permission is needed to start translation.`)를 띄운다. — 설계 D:276 예
