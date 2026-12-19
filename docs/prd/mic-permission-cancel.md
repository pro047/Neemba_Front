# PRD: 권한 창 취소 오분류·설정 안내 잔존 보정 (mic-permission-cancel)

작성일: 2026-12-16 · 선행 PRD: [mic-permission.md](mic-permission.md) · 출처: mic-permission 실기기 확인(2026-12-16) D:285
`HANDOFF.json` 의 `permanent.mines` 와 코드 규칙(lib/ 에는 logD·diag 만, print·debugPrint 금지)은 그대로 적용한다. 이 PRD 에 없는 것은 mic-permission.md 가 정본이다.

## 1. 개요
mic-permission(d3b94a6)의 실기기 확인에서 두 결함이 나왔다.

1. 한 번도 거부하지 않은 상태에서 권한 창을 뒤로 가기로 닫으면, 앱이 "다시 묻지 않기"로 분류해 `Microphone permission is off. Allow it in Settings.` 와 `Settings` 버튼을 띄운다. 실제로는 다음 Start 에 권한 창이 다시 뜬다.
2. `Settings` 버튼이 있는 안내가 사라지지 않고, 세션이 LIVE 가 된 뒤에도 자막 상자 아래를 가린다.

## 2. 재현 (실측 2026-12-16, 테스트 기기 SM-A716S R3CN500J1JZ, d3b94a6 debug ENV=prod)
- 결함 1: 권한 회수·플래그 초기화 → 앱 실행 시 권한 창을 뒤로 가기로 닫음 → MIC Start → 권한 창 → 바깥 탭 3곳(창 닫히지 않음) → 뒤로 가기 → diag `mic.permission result=permanentlyDenied cancelled=false canAskAgain=false`, 설정 안내 표시. 권한 플래그에 USER_SET·USER_FIXED 없음. 이어서 Start → 권한 창이 다시 뜸.
- 결함 2: 다시 묻지 않기 상태에서 Start → 설정 안내 → 8초 넘게 남음 → Settings → 설정에서 허용 → 복귀 → Start → LIVE 화면에서도 안내가 남아 있음.
- 같은 날 실측한 rationale(요청 후 `shouldShowRequestPermissionRationale`) 값: 첫 거부 직후 true, 두 번째 거부 직후 false(USER_FIXED), 다시 묻지 않기 상태에서 요청 직후 false, 한 번도 거부 안 한 상태에서 뒤로 가기 직후 false.
- [코드 확인] 원인 1: Kotlin 은 `grantResults` 가 비었을 때만 cancelled 로 표시하고(MainActivity.kt 의 onRequestPermissionsResult), Dart 분류는 canAskAgain==false 면 permanentlyDenied 다(lib/mic_permission.dart classifyMicPermissionReply 규칙 3). 요청 후 rationale 하나로는 "결정 없이 닫음"과 "다시 묻지 않기"가 구분되지 않는다.
- [코드 확인] 원인 2: Flutter SnackBar 는 action 이 있으면 persist 기본값이 true 다 (flutter/packages/flutter/lib/src/material/snack_bar.dart:303).

## 3. 사용자 스토리

### US-1: 결정 없이 닫은 권한 창은 다시 묻기로 안내
**설명:** 청취자로서, 권한 창을 실수로 닫았을 때 설정 앱으로 보내지지 않고 다음 Start 에 다시 물어봐 주길 원한다.
**수용 기준:**
- [ ] 한 번도 거부하지 않은 상태에서 Start 로 뜬 권한 창을 뒤로 가기로 닫으면 `Microphone permission is needed to start translation.` 가 설정 버튼 없이 보인다 — 확인: 테스트 + 수동(실기기)
- [ ] 그 다음 Start 에서 권한 창이 다시 뜬다 — 확인: 수동(실기기)
- [ ] 첫 거부 → 버튼 없는 안내, 두 번째 거부 → 설정 안내, 다시 묻지 않기 상태의 Start → 권한 창 없이 설정 안내 (mic-permission 의 동작 유지) — 확인: 테스트 + 수동(실기기)
- [ ] 위 모든 거부·취소 경우에 세션 생성 요청 0회, logcat FATAL 0건 — 확인: 테스트 + 수동(실기기)

### US-2: 설정 안내는 몇 초 뒤 사라짐
**설명:** 청취자로서, 설정 안내가 번역 화면을 계속 가리지 않기를 원한다.
**수용 기준:**
- [ ] `Settings` 버튼이 있는 안내도 버튼 없는 안내와 같이 몇 초 뒤 저절로 사라진다 — 확인: 테스트 + 수동(실기기)
- [ ] 사라지기 전에는 `Settings` 버튼이 동작한다 (앱 정보 화면이 열린다) — 확인: 수동(실기기)

## 4. 기능 요구사항
- FR-1: "다시 묻지 않기" 판정은 요청 후 rationale 만으로 하지 않는다. 요청 **전** rationale 값과, 기기에 저장한 "이 앱에서 마이크 권한이 거부된 적 있음" 기록을 함께 본다 (사용자 결정 2026-12-16 (가)). 응답 시간 기반 판정은 쓰지 않는다.
- FR-2: 다시 묻지 않기 = 요청 후 rationale 이 false 이고, (요청 전 rationale 이 true 였거나, 거부된 적 있음 기록이 있는) 경우. 그 밖의 거부는 "한 번 거부"(설정 버튼 없음)다.
- FR-3: 권한이 허용되면 시스템은 거부된 적 있음 기록을 지운다.
- FR-4: 설정 안내 SnackBar 는 persist 하지 않는다 — 버튼 없는 안내와 같은 기본 표시 시간 뒤 사라진다 (사용자 결정 2026-12-16 (가)).
- FR-5: mic-permission 설계 결정 D:276("빈 결과 = 한 번 거부")은 유지한다. 이 PRD 는 빈 결과가 아닌 취소를 다룬다.
- FR-6: 새 의존성을 추가하지 않는다. 기록 저장은 Android 플랫폼 기능(예: SharedPreferences)으로 Kotlin 쪽에서 한다.

## 5. 엣지 정책
- 기존 데이터: 기존 mic-permission 테스트 중 "canAskAgain=false → permanentlyDenied" 를 단언하는 것은 이 PRD 의 FR-2 로 기대값이 바뀔 수 있다. 근거는 이 PRD 의 2절 재현이다.
- 오류: 기록 읽기·쓰기가 실패하면 "거부된 적 없음"으로 간주한다 (설정 버튼 없는 안내 쪽으로 기운다).

## 6. 하지 않는 것
- 사용자가 설정 앱에서 권한을 초기화했을 때 저장 기록이 낡는 경우 — 한 번 잘못 안내될 수 있음을 받아들인다 (사용자 결정 2026-12-16).
- 앱 시작 시 권한 요청(MainActivity 의 configureFlutterEngine) 변경, iOS, URL 탭.

## 7. 성공 지표
- 실기기에서 mic-permission 체크리스트 D:281~D:289 와 이 PRD 의 US-1·US-2 가 모두 기대대로 보이고, 거부·취소 경우 전부 FATAL 0건·mic.start.ok 0건.

## 8. 승인된 결정 (설계 게이트, 사용자 답 2026-12-16 — 바꾸려면 사람 승인 필요)
- 앱 시작 때 뜨는 권한 창(설치 직후 자동으로 뜨는 것)에서 거부한 것도 "거부된 적 있음" 기록에 반영한다. 아니면 시작 창에서 두 번 거부한 사용자가 Start 를 눌러도 설정 버튼 없는 안내만 받아 설정으로 갈 길이 없다. — 설계 D:180 예
