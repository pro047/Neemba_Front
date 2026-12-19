# PRD: URL 탭 TTS 를 서버 합성(Google Cloud TTS)으로 전환 (url-server-tts)

작성일: 2026-12-17 · 출처: 사용자 요청 2026-12-17 · 관련: 코드 감사 #11·#12 (HANDOFF.json planned_stream D.audit_2026_12_15)
`HANDOFF.json` 의 `permanent.mines` 와 코드 규칙(lib/ 에는 logD·diag 만, print·debugPrint 금지)은 그대로 적용한다.

## 1. 개요
URL(RTMP) 탭은 자막을 기기 내장 TTS(flutter_tts, `lib/tts_service.dart`)로 읽고, MIC 탭은 서버 합성 TTS(`lib/mic_server_tts_service.dart` → neemba `POST /api/mic/tts` → Google Cloud Text-to-Speech)로 읽는다. MIC 탭을 서버 TTS 로 바꾼 이유는 "기기 내장 flutter_tts 가 지원하지 않는 언어(예: 스와힐리)" 때문이다 (커밋 63d367c 2026-07-20). URL 탭을 기기 TTS 로 남긴 이유는 기록에 없다 (2026-12-17 git 로그·HANDOFF·docs·남은 세션 기록 확인).

이 기능은 URL 탭도 MIC 탭과 같은 서버 TTS 로 자막을 읽게 해, 기기에 스와힐리 음성이 없을 때 영어로 읽히는 문제를 없앤다.

## 2. 목표
- URL 탭의 자동 읽기와 줄 탭 재생이 서버 합성 음성으로 나온다.
- 타깃 언어가 스와힐리면 기기 음성 설치 여부와 무관하게 스와힐리 음성으로 읽힌다 (서버가 그 언어 합성에 성공하는 한).
- 서버는 바꾸지 않는다.

## 3. 사용자 스토리

### US-1: URL 탭 자막을 서버 음성으로 듣기
**설명:** URL 탭 청취자로서, 내 타깃 언어 음성으로 자막을 듣고 싶다. 기기에 그 언어 음성이 없다고 영어로 읽히면 알아듣지 못하기 때문이다.
**수용 기준:**
- [ ] URL 탭에서 새 자막 줄이 오면 그 줄이 서버 TTS(`POST /api/mic/tts`)로 합성돼 재생된다. 요청 언어는 지금 URL 탭이 쓰는 타깃 언어 로케일(`LanguageOption.ttsLocale`, 영어 `en-US`·스와힐리 `sw-KE`)이다 — 확인: 테스트(가짜 HTTP) + 수동(실기기)
- [ ] 자막 줄을 탭하면 그 줄이 서버 TTS 로 재생되고, 재생 중인 줄을 다시 탭하면 멈춘다 (지금 URL 탭의 탭 동작 유지) — 확인: 테스트 + 수동(실기기)
- [ ] Clear Text 를 누르면 대기 중인 읽기와 재생 중인 음성이 멈춘다 (지금 동작 유지, d2c1caa) — 확인: 테스트
- [ ] 타깃 언어가 스와힐리일 때 실기기에서 스와힐리 음성으로 읽힌다 — 확인: 수동(실기기)
- [ ] URL 탭은 더 이상 기기 TTS(flutter_tts)로 읽지 않는다 — 확인: 테스트

**실패 시:**
- 서버 TTS 요청이 실패하면 그 줄은 읽지 않고 다음 줄로 넘어간다. 기기 TTS 로 대신 읽지 않는다 (사용자 결정 2026-12-17, MIC 탭과 같은 동작). 자막 표시와 세션은 영향을 받지 않는다.
- 서버가 요청 언어 대신 대체 언어(영어)로 합성했다고 알려주면, 지금 URL 탭의 대체 안내 SnackBar(`<언어> 음성을 지원하지 않아 영어 음성으로 재생합니다.`)를 줄 탭 재생 때 보인다 — MIC 탭에 같은 동작이 있으면 그것을 따른다 (설계에서 확인).

## 4. 기능 요구사항
- FR-1: URL 탭은 MIC 탭과 같은 서버 TTS 서비스 구현(`MicServerTtsService`)을 쓴다. 엔드포인트는 기존 `POST /api/mic/tts` 그대로다 (사용자 결정 2026-12-17). neemba 서버는 바꾸지 않는다.
- FR-2: 서버 TTS 실패 시 기기 TTS 로 대체하지 않는다 (사용자 결정 2026-12-17).
- FR-3: `flutter_tts` 의존성과 `lib/tts_service.dart` 는 이번에 지우지 않는다 (사용자 결정 2026-12-17 — 의존성 제거는 동작 확인 뒤 따로 정한다). URL 탭에서 쓰지 않게 될 뿐이다.
- FR-4: 새 의존성을 추가하지 않는다.

## 5. 엣지 정책
- 오류: 서버 TTS 실패는 FR-2. 네트워크 단절 중에도 자막 수신·표시 경로는 지금과 같다.
- 탭 이동·dispose: URL 탭이 dispose 되면 그 탭의 대기 중인 읽기와 재생이 멈춘다. MIC 탭의 읽기·재생에 영향을 주지 않는다.
- 기존 데이터: 기존 URL 탭 테스트 중 `TextToSpeechService`(flutter_tts) 주입을 전제로 한 것은 서버 TTS 주입으로 바뀐다. 근거는 이 PRD 의 FR-1 이다. 자막·세션·Clear 관련 단언은 바꾸지 않는다.

## 6. 하지 않는 것
- neemba 서버 변경 (새 엔드포인트, 인증·요청 횟수 제한 추가 — `/api/mic/tts` 가 무인증·무제한인 것은 기존 문제로 따로 다룬다).
- `flutter_tts` 의존성·`lib/tts_service.dart` 삭제.
- MIC 탭 TTS 동작 변경.
- TTS 재생 속도·음성 종류(voice name) 선택.
- iOS 실기기 확인 (검증 수단 없음).

## 7. 화면·사용 흐름
- 화면 변화 없음. 재생 중인 줄의 아이콘 표시(정지 아이콘)는 지금 URL 탭 동작을 유지한다.

## 8. 기술적 고려
- [코드 확인 2026-12-17] URL 탭 TTS 사용처: `lib/rtmp_translation_tab.dart:348`(onText → enqueue), `:353`(handleTap → speakAt, usedFallback SnackBar), `:376`(currentSpeakingIndex), `:531`(Clear → stop). 주입은 `lib/mode_select_screen.dart:17` `textToSpeechServiceProvider` → `RtmpTranslationTab(service:)`.
- [코드 확인 2026-12-17] MIC 탭 서버 TTS provider: `lib/provider/mic_server_tts_provider.dart` (앱 전역 Provider 1개, onDispose 에서 dispose).
- 두 탭이 서버 TTS 인스턴스를 공유할지 탭마다 둘지는 설계에서 정한다. 공유하면 한 탭의 stop·Clear 가 다른 탭의 재생을 끊을 수 있다.
- [코드 확인 2026-12-17, neemba] `/api/mic/tts` 는 Google Cloud TTS(`texttospeech.googleapis.com/v1/text:synthesize`)를 `voice: { languageCode }` 만으로 부르고 MP3 를 돌려준다. 같은 (언어, 문장)은 서버 LRU 캐시로 재합성하지 않는다 (`services/node/src/router/mic.ts:105-163`). 요청 언어 실패 시 영어로 대체한다.
- 비용 [추정 2026-12-17]: 영어 분당 단어 p90 179(실측) × 약 6자 ≈ 시간당 6.4만 자. 단가 Standard $4·Neural2 $16 / 100만 자, 무료 월 100만~400만 자(웹 검색, 공식 페이지 미확인). 음성 등급 미지정이라 과금 등급 미확인. $16 기준 예배 1시간 약 $1.
- 실기기 확인에는 실제 RTMP 송출이 필요하다 — 예배 시간 외에는 neemba dev 스택 + ffmpeg 송출 레시피(HANDOFF machine_state.emulator, dev 도 실제 STT·DeepL 과금).
- 위젯 테스트에서 audioplayers 생성자가 플랫폼 채널을 때리는 지뢰가 있다 (HANDOFF mines) — 기존 MIC 탭 테스트의 주입 방식을 따른다.

## 9. 성공 지표
- 실기기 URL 세션에서 타깃 언어 영어·스와힐리 각각 자막이 그 언어 음성으로 들린다.

## 10. 결정 필요
- 서버가 영어로 대체 합성했을 때 자동 읽기(줄 탭이 아닌 경우)에도 대체 안내를 보일까? — 아니오면 대체 안내는 줄 탭 재생 때만 보인다 (지금 URL 탭 동작)

## 11. 승인된 결정 (설계 게이트, 사용자 답 2026-12-17 — 바꾸려면 사람 승인 필요)
- 줄을 탭해 재생이 시작되면 그 줄에 즉시 정지 아이콘을 보이고, 재생이 끝나면 재생 아이콘으로 되돌린다. — 설계 D:170 예
- 서버가 영어로 대체 합성했을 때 자동 읽기(줄 탭이 아닌 경우)에는 대체 안내 SnackBar 를 보이지 않는다. 대체 안내는 줄 탭 재생 때만 보인다. — 설계 D:171 아니오 (최종 답 2026-12-17 11:05, APPROVALS.md. CHECKLIST 의 '예'는 앞 회차 값)
