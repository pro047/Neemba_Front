# 기능 PRD: 연결 상태 색 표시 — 영어 문구 + 색 동그라미, 세션 밖에서도 표시 (link-status-dot)

작성 2026-12-04. link-status(develop 병합됨)의 후속. 요구사항 정본은 이 문서다.
`HANDOFF.json` 의 `permanent.mines` 와 코드 규칙은 그대로 적용한다. link-status 의 동작 결정(docs/prd/link-status.md)은 표시 방식 외에는 그대로다.

## 왜
- link-status 실물 확인(2026-12-04) 뒤 사용자 요청: 문구는 영어로, 상태는 색 동그라미로 구분하고, 세션이 없을 때도 상태를 보인다.

## 현재 코드 사실 (develop link-status 병합 직후 기준 — 설계 시 재확인할 것)
- `lib/link_status.dart`: `LinkStatus { starting, connected, reconnecting, disconnected }`, 전이 함수 `linkStatusAfter`, 문구 `linkStatusLabel`(starting·reconnecting='재연결 중', connected='연결됨', disconnected='끊김'), 위젯 `LinkStatusLine`(null 이면 아무것도 그리지 않음, `lineKey`).
- 상태 줄은 두 탭의 세션 중 화면에만 있다(`lib/rtmp_translation_tab.dart` successView, `lib/mic_translation_tab.dart` 의 같은 화면). Start 전 화면에는 없다.
- 테스트가 한국어 문구와 "세션 밖에서는 줄이 없다"를 직접 검사한다(test/link_status_test.dart, test/rtmp_translation_tab_lifecycle_test.dart, test/mic_translation_tab_lifecycle_test.dart).

## 승인된 결정 (사용자 승인 2026-12-04 — 바꾸려면 사람 승인 필요)
1. 상태별 문구와 색:
   | 상태 | 문구 | 동그라미 색 |
   |---|---|---|
   | 세션 없음(Start 전·Stop 후·실패로 끝난 뒤) | Not connected | 회색 |
   | 첫 연결 중(starting) | Not connected | 회색 |
   | 연결됨(connected) | Live | 초록 |
   | 재연결 중(reconnecting) | Reconnecting | 노랑 |
   | 끊김(disconnected, park) | Connection error | 빨강 |
2. 동그라미는 문구 앞에 둔다. **문구는 그대로 함께 보인다**(색만으로 구분하지 않는다).
3. 두 탭 모두, 세션 중 화면과 Start 전 화면에 보인다. 위치는 탭 안 오른쪽 위다(2026-12-05 변경 — 처음 승인은 "언어 선택 아래 한 줄"). Start 전 화면은 탭 제목(URL/MIC)과 같은 줄의 오른쪽 끝, 세션 중 화면은 언어 선택 위 줄의 오른쪽 끝이다. 상태 문구는 labelSmall, 제목과 세로 정렬(위 여백 없음).
4. 상태 전이·재시도·토스트 동작은 바꾸지 않는다(link-status 그대로). 바뀌는 것은 표시뿐이다.

## 사용자 스토리

### US-1: 색으로 상태를 한눈에 본다
청취자로서, 문구를 읽지 않아도 동그라미 색으로 지금 상태를 알고 싶다.
- [ ] 연결된 동안 초록 동그라미와 'Live' 가 보인다.
- [ ] 재연결 중에는 노랑 동그라미와 'Reconnecting' 이 보인다.
- [ ] park 로 끊긴 동안에는 빨강 동그라미와 'Connection error' 가 보인다.
- [ ] 상태가 바뀌면 같은 줄의 색과 문구가 함께 바뀐다(줄이 두 개가 되지 않는다).

### US-2: 세션이 없을 때도 상태를 본다
청취자로서, Start 를 누르기 전에도 지금 연결돼 있지 않다는 것을 보고 싶다.
- [ ] 앱을 열면 두 탭 모두 Start 위(언어 선택 아래)에 회색 동그라미와 'Not connected' 가 보인다.
- [ ] Start 를 누르고 첫 연결이 끝나기 전까지 회색 'Not connected' 이고, 연결되면 초록 'Live' 로 바뀐다.
- [ ] Stop 하거나 세션이 실패로 끝나면 회색 'Not connected' 로 돌아온다.

## 기능 요구사항
- FR-1: 상태 줄은 동그라미(상태별 색)와 영어 문구를 한 줄에 보여야 한다.
- FR-2: 상태 줄은 두 탭의 Start 전 화면과 세션 중 화면 모두에 같은 자리로 있어야 한다.
- FR-3: 세션이 없을 때와 첫 연결 중에는 회색 'Not connected' 여야 한다.
- FR-4: 한국어 상태 문구('연결됨'·'재연결 중'·'끊김')는 화면에 남지 않아야 한다.
- FR-5: link-status 의 상태 전이·재시도·토스트 동작은 바뀌지 않아야 한다.

## 설계 게이트에서 사람이 답한 결정 (2026-12-05, sap answer)
- D:152 예 — 동그라미 색은 Material 기본 상수 Colors.grey·Colors.green·Colors.amber·Colors.red (노랑은 amber).

## 실물 확인 결과 (2026-12-05, 테스트 기기 SM-A716S, prod, debug 빌드)
- D:155 통과 — 두 탭 Start 전 회색 'Not connected'.
- D:156 통과 — 두 탭 세션 중 초록 'Live'(위치 이동 뒤 878aebd 에서 재확인).
- D:157 통과 — 어두운 배경에서 회색·노랑(amber) 구분됨(사용자 육안 판단).
- 빨강 'Connection error' 실기기 표시는 미확인 — park 를 만들 방법이 없다(link-status D:304 전제 미성립). 위젯 테스트로만 고정.
- Start 전과 세션 중의 상태 표시 높이는 약 13px 다르다(스크린샷 y≈419 대 y≈406).

## 이후 변경 (2026-12-05, 사용자 결정 — 위 표·스토리의 문구보다 이 절이 우선)
- 문구 전부 대문자: `NOT CONNECTED` / `LIVE` / `RECONNECTING` / `CONNECTION ERROR` (affac22, 테스트 기대값 89곳 dc1ed4c — 사용자 승인).
- `LIVE` 동안만 동그라미가 깜빡인다: 투명도 1.0↔0.2, 반주기 0.8초, easeInOut. 다른 상태는 정지. OS '애니메이션 제거' 설정이면 정지 (64a404c). 테스트는 `test/flutter_test_config.dart` 가 깜빡임을 기본으로 끈다 — 켜 두면 기존 탭 테스트 86건이 실패(77건 pumpAndSettle timed out, 실측).
- 상태 문구 글자 크기: labelSmall 의 fontSize 11 → 10 (bf1065b).
- 실물 확인 [실측 2026-12-05, 테스트 기기·prod debug]: 대문자 문구·LIVE 깜빡임·글자 크기 10 사용자 확인.

## 범위 밖
- 상태 전이 규칙·재시도 정책·토스트·서버·iOS 변경, 다른 화면 문구의 영어화, 다크/라이트 테마 전환.

## 결정 필요
- 색 값을 Material 기본색(초록·노랑·빨강·회색 계열)에서 고르나? 아니오면 사용자가 색 코드를 지정한다.

## 완료 조건
- 자동: `flutter analyze`·`flutter test` 종료 코드 0. 기존 테스트의 한국어 문구·"세션 밖 줄 없음" 기대값은 이 PRD 의 결정에 따라 바뀐다 — 그 외 기대값 변경·삭제·skip 없음. 새 테스트로 고정:
  - 다섯 경우(세션 없음·starting·connected·reconnecting·disconnected)마다 문구와 동그라미 색이 표와 같다.
  - 두 탭의 Start 전 화면에 회색 'Not connected' 줄이 있고, Stop·실패 종료 뒤 다시 회색 'Not connected' 다.
- 실기기(파이프라인 밖, 런처 세션 — 테스트 기기 SM-A716S, prod): 두 탭에서 Start 전 회색 'Not connected', 세션 중 초록 'Live' 를 스크린샷으로 확인.
