# PRD: 앱 시작 권한 창 결과를 진단 기록에 남기기 (mic-startup-diag)

작성일: 2026-12-19 · 선행 PRD: [mic-permission-cancel.md](mic-permission-cancel.md) · 출처: mic-permission-cancel 실기기 D:187 미재현 실패 1건(2026-12-17)
`HANDOFF.json` 의 `permanent.mines` 와 코드 규칙(lib/ 에는 logD·diag 만, print·debugPrint 금지)은 그대로 적용한다.

## 1. 개요
앱 시작 때 뜨는 권한 창(시작 창)의 결과는 Kotlin 이 "거부된 적 있음" 기록에만 반영하고 Dart·진단 기록에는 아무것도 남기지 않는다. 그래서 D:187 같은 실패(시작 창에서 거부했는데 기록이 비어 Settings 안내가 안 뜸)가 다시 나도 원인을 가를 수 없다. 이 기능은 동작을 바꾸지 않고, 시작 창의 요청·결과 사실을 진단 기록에 남겨 다음 발생 때 원인을 가를 수 있게 한다.

## 2. 배경 (실측·코드 확인)
- [실측 2026-12-17] D:187 실기기 4회 중 1회 실패: 시작 창 첫 거부 뒤 `shared_prefs/mic_permission.xml` 이 `<map />`(비어 있음), 두 번째 시작 창 거부 후 Start 에서 `mic.permission result=denied deniedBefore=false` → Settings 버튼 없는 안내. 같은 조건 재현 3회는 모두 정상. 2026-12-19 회차도 정상(`deniedBefore=true`).
- [코드 확인] 시작 창 요청: `MainActivity.kt` configureFlutterEngine(:30-42), 결과 처리: onRequestPermissionsResult 의 `recordRequestCode` 분기(:114-118) — `micIndex >= 0 && grantResults.isNotEmpty()` 일 때만 `recordMicResult(granted, canAskMicAgain())`.
- 남은 원인 후보 3개(서로 다른 흔적을 남겨야 가를 수 있다): (A) 시작 창 결과 콜백이 오지 않음, (B) 결과는 왔지만 grantResults 가 비었거나 RECORD_AUDIO 가 없음, (C) 결과는 왔지만 그 순간 rationale 이 false 라 기록하지 않음.

## 3. 사용자 스토리

### US-1: 시작 창의 요청·결과가 다음 Start 의 진단 기록에 남는다
**설명:** 개발자로서, 마이크 권한 안내가 기대와 다르게 나왔을 때 진단 로그 한 줄로 시작 창에서 무슨 일이 있었는지 알고 싶다.
**수용 기준:**
- [ ] 시작 창을 띄웠으면 그 요청 사실(시각)이 기기에 남는다 — 확인: 수동(실기기, shared_prefs)
- [ ] 시작 창 결과가 오면 결과 사실(결과 개수, RECORD_AUDIO 포함 여부, 허용 여부, 그 순간 rationale, 거부 기록을 썼는지)이 기기에 남는다 — 확인: 수동(실기기)
- [ ] MIC Start 의 `mic.permission` 진단 기록(허용이 아닌 경우에만 남는 기존 기록)에 위 요청·결과 사실이 함께 찍힌다. 결과가 없으면 "결과 없음"으로 구분된다 — 확인: 테스트(가짜 채널 응답) + 수동(실기기)
- [ ] 권한 분류·안내 문구·Settings 버튼 동작은 지금과 같다 — 확인: 기존 테스트 통과

## 4. 기능 요구사항
- FR-1: 동작을 바꾸지 않는다. `classifyMicPermissionReply` 의 분류 규칙과 거부 기록(`denied_before`) 규칙은 그대로다.
- FR-2: 시작 창 요청·결과 사실은 Kotlin 이 기존 `mic_permission` SharedPreferences 에 저장하고, 기존 권한 요청 채널 응답에 실어 Dart 로 보낸다. 새 채널·새 의존성을 만들지 않는다.
- FR-3: 저장하는 것은 사실 값(시각·개수·불리언)뿐이다. 기기 식별자·사용자 데이터는 넣지 않는다.
- FR-4: 시작 창이 다시 뜨면(앱 재시작 등) 이전 요청·결과 사실은 새 것으로 덮어쓴다 — 가장 최근 시작 창 1회분만 남긴다.

## 5. 엣지 정책
- 저장·읽기 실패: 사실 값 없이 진행한다(진단 기록에 빠짐). 권한 흐름은 영향받지 않는다.
- 시작 창이 뜨지 않은 실행(이미 허용 상태): 요청 사실을 새로 쓰지 않는다.

## 6. 하지 않는 것
- D:187 실패 자체의 수정(원인이 갈린 뒤 따로 정한다), 시작 창 요청 방식 변경, iOS, URL 탭.
- 허용(granted) 경우의 `mic.permission` 기록 추가.

## 7. 성공 지표
- 실기기에서 권한 회수 → 앱 실행 → 시작 창 거부 → MIC Start 거부 시, `mic.permission` 진단 기록에 시작 창 요청 시각과 결과 사실이 찍힌다. 시작 창을 띄운 직후 앱을 강제 종료해 결과가 없는 경우에는 "결과 없음"이 구분돼 찍힌다.
