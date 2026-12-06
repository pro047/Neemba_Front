# 기능 PRD: 화면을 끈 채 듣기 — 네이티브 foreground service (fgs-listen)

작성 2026-11-29. 마일스톤 M2. 요구사항 정본은 이 문서다. M1(screen-awake)·mic-bg-toast 는 develop 에 병합돼 있다(7da1c3b).
`HANDOFF.json` 의 `permanent.mines` 와 코드 규칙은 그대로 적용한다.

## 왜
- 청취자는 자막을 읽는 것과 함께 화면을 끈 채 TTS 로 듣는 경우도 대응해야 한다(사용자 결정 2026-11-28 "둘 다 대응").
- [실측 2026-11-28/29, 테스트 기기 SM-A716S·Android 13·절전 모드 ON·충전 해제, prod] 화면을 끄면 약 18~25초 뒤 OS 가 네트워크를 막는다
  (DNS 실패·ping 무응답 → dart:io 가 1001 로 닫음). Dart 타이머와 프로세스는 멈추지 않았다(isFrozen=false). 원인은 네트워크 차단이다.
- [추정] foreground service(procState FOREGROUND_SERVICE)는 Doze·절전 모드의 네트워크 차단에서 예외다 — 실기기로 확인해야 한다.

## 현재 코드 사실 (develop 3236867 기준 — 설계 시 재확인할 것)
- `android/app/src/main/AndroidManifest.xml`: 권한은 RECORD_AUDIO·INTERNET 뿐. <service> 없음.
- `android/app/src/main/kotlin/app/neemba/translation/MainActivity.kt`: RECORD_AUDIO 요청 + MethodChannel `app.neemba.translation/screen_awake`(enable/disable → FLAG_KEEP_SCREEN_ON).
- `lib/screen_awake.dart`: ScreenAwakeController(owner 집합 hold/release, 첫 hold 에서 켜고 마지막 release 에서 끔, diag 'screen.awake'), isAppForeground(resumed 만 true).
- 세션 수명 지점: 두 탭이 세션 시작에서 screenAwake.hold, Stop·dispose·실패·giveup 에서 release 한다 (lib/rtmp_translation_tab.dart, lib/mic_translation_tab.dart).
- `lib/ws_client.dart` setForeground(false) 동안 끊기면 재시도를 park(diag 'ws.park') 하고 setForeground(true) 에서 새 예산으로 재개('ws.resume').
  RTMP 탭만 didChangeAppLifecycleState 에서 setForeground 를 부른다. MIC 탭은 park 하지 않는다.
- targetSdk = flutter.targetSdkVersion ([실측] 설치본 targetSdk=36), minSdk = flutter.minSdkVersion ([실측] 24).
- 배포 채널: GitHub Releases + Obtainium (Play 아님).

## 승인된 결정 (사용자 승인 2026-11-28~29 — 바꾸려면 사람 승인 필요)
1. **패키지 추가 없이 네이티브**: Kotlin Service 1개 + MethodChannel. pubspec 의존성 추가 금지.
2. 서비스 타입: RTMP 세션 = `mediaPlayback`, MIC 세션 = `microphone|mediaPlayback`. 매니페스트에 FOREGROUND_SERVICE·FOREGROUND_SERVICE_MEDIA_PLAYBACK·FOREGROUND_SERVICE_MICROPHONE·POST_NOTIFICATIONS 와 <service> 선언.
3. 서비스 수명 = 세션 수명. 시작은 Start 버튼을 누른 흐름 안에서(앱이 foreground 일 때) 한다 — microphone 타입은 while-in-use 제한 때문에 백그라운드에서 시작하면 안 된다. 끝나는 모든 경로(Stop·dispose·실패·giveup)에서 멈춘다.
4. **park 와의 관계**: 서비스가 실행 중이면 RTMP 는 비-foreground 에서도 park 하지 않고 평소처럼 재시도한다. 서비스 시작이 실패했을 때만 M1 처럼 park 한다.
5. **알림 권한(POST_NOTIFICATIONS, Android 13+) 거부 시**: 권한이 필요하다는 안내를 보여주고, 세션은 그대로 시작한다(화면이 켜진 동안의 M1 기능은 권한 없이 동작).
6. 알림: "Neemba 번역 중" 류의 문구, 탭하면 앱으로 돌아온다. 알림 안에 Stop 버튼은 두지 않는다.

## 설계 게이트에서 사람이 답한 결정 (2026-11-29, sap answer — 모두 아니오)
- D:288 알림 권한은 Start 를 누를 때마다 요청하지 않는다. 앱을 실행할 때 MainActivity 가 RECORD_AUDIO 와 함께 한 번 요청하고, Start 에서는 권한 상태만 읽어 안내한다.
- D:289 권한이 거부된 상태여도 안내는 앱 실행당 한 번만 띄운다. 같은 실행 안에서 두 번째 Start 를 누를 때는 안내하지 않는다.

## 범위 밖
- iOS, Play 정책 신고서, 재시도 예산·토스트 문구 변경, 서버.

## 완료 조건
- 자동: `flutter analyze`·`flutter test` 종료 코드 0, 기존 테스트 삭제·skip·기대값 변경 없음. 새 테스트로 고정:
  - 두 탭의 세션 시작·Stop·dispose·실패·giveup 마다 서비스 시작·중지 호출이 짝이 맞는다(중지 누락 0), 타입이 탭별로 맞다.
  - 서비스 실행 중이면 비-foreground 에서도 park 하지 않는다. 서비스 시작 실패 시에는 지금처럼 park 한다.
  - 알림 권한 거부 시 안내가 보이고 세션은 시작된다.
- 실기기(파이프라인 밖, 런처 세션 — 테스트 기기 SM-A716S, 절전 모드 ON·충전 해제):
  - RTMP 세션 5분 잠금: `ws.disconnect` 0건, 또는 끊겨도 잠금 중에 `ws.reconnect.ok`.
  - MIC 세션 2분 잠금: 세션 유지(`mic.shutdown` 없음), `dumpsys audio` 에 MIC 클라이언트 유지.
  - 세션 중 알림이 보이고 Stop 하면 사라진다. 알림 권한 거부 상태에서도 서비스가 도는지(알림만 안 보이는지) 확인.
