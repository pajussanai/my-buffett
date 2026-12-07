# Phase 5-2 Firebase Authentication 연결(코드·로컬 검증)

작성일: 2026-11-30 · Firebase 프로젝트: `my-buffett-dev`(Email/Password). Authentication만 쓰고 Firestore·Realtime Database·Storage는 쓰지 않는다.
DB 변경, 배포, 운영 Secret 등록, Firebase 결제·서비스 계정 생성은 하지 않았다.

## 구조
```
Flutter(firebase_auth) ── ID 토큰(Authorization: Bearer) ──▶ Workers(/auth/me·/auth/logout·/auth/revoke-others)
                                                             ├ RS256 검증: aud=my-buffett-dev, iss=https://securetoken.google.com/my-buffett-dev
                                                             ├ ALLOWED_UIDS 허용 목록(비밀값)
                                                             └ Neon(mb_api, RLS, 활성 사용자 1명)
```
Firebase 로그인만으로는 데이터에 접근할 수 없다. Workers 허용 목록과 DB 등록(`app_user`)을 모두 통과해야 한다.

## 앱 동작
| 상태 | 화면 |
|---|---|
| Firebase 설정값 없음(`apiKey`·`appId` 비어 있음) | "Firebase 설정 전" 안내. 로그인·앱 화면에 들어가지 않음 |
| 로그인 상태 확인 중(웹은 저장된 세션 복원 대기) | 대기 화면 |
| 로그아웃 | 로그인 화면(이메일, 비밀번호 표시/숨김, 로그인, 재설정 메일). **회원가입 없음** |
| 로그인 | 기존 앱 화면. 설정 > 계정에서 데이터 접근 상태(`GET /auth/me`)를 확인하고, 로그아웃(모든 기기)·다른 기기 로그아웃을 할 수 있음 |

데이터 접근 상태 표시(Workers 응답 코드와 대응):
- 200 → 허용됨
- 403 `not_allowed` → 허용 안 됨
- 403 `account_unavailable` → 미등록
- 401 `session_revoked` → 세션 만료
- 그 밖의 401 → 인증 실패
- 5xx → 서버 오류
- API 주소 미설정 → 연결 전(요청하지 않음)

API 클라이언트(`lib/api/api_client.dart`):
- 요청마다 현재 사용자의 ID 토큰을 붙인다.
- 401 `token_expired`·`invalid_token`이면 토큰을 강제로 갱신해 한 번만 다시 보낸다.
- 요청 본문에 `user_id`를 보내지 않는다.
- 주소는 https만 받는다. 로컬 개발용 `localhost`·`127.0.0.1`만 http를 허용한다.
- 토큰은 로그나 예외 문자열에 남기지 않는다.

로그아웃:
- 서버 폐기(`POST /auth/logout`)를 먼저 하고 Firebase 로그아웃을 한다. 서버 폐기가 실패해도 이 기기에서는 로그아웃하고 안내를 표시한다.
- 로그아웃 후 1초 동안 로그인 버튼을 막는다. 같은 초에 다시 로그인하면 서버가 거부하기 때문이다.

## Workers 변경
- `wrangler.jsonc`: `FIREBASE_PROJECT_ID = "my-buffett-dev"`(공개값), `ALLOWED_ORIGINS = ""`(CORS 허용 출처, 기본은 CORS 없음).
- CORS:
  - 정확히 일치하는 출처만 허용한다. credentials는 쓰지 않는다.
  - 사전 요청(OPTIONS)은 인증·DB 없이 204를 돌려준다.
  - 오류 응답에도 허용 헤더를 붙여, 웹 앱이 오류 코드를 읽을 수 있게 한다.

## 사용자가 해야 할 일(순서대로)
1. **Firebase Web 설정 연결**(둘 중 하나)
   - FlutterFire CLI(권장, 무료):
     ```
     npm install -g firebase-tools          # 또는 프로젝트 전용 Node 로: .tools/node/npx firebase-tools
     firebase login                         # 브라우저에서 직접 로그인(토큰을 공유하지 않음)
     dart pub global activate flutterfire_cli
     flutterfire configure --project=my-buffett-dev --platforms=web --out=lib/firebase_options.dart
     ```
     Firebase 프로젝트에 Web 앱이 없으면 CLI가 하나 등록한다(무료). 생성된 `lib/firebase_options.dart`가 지금의 자리 파일을 대체한다.
   - 또는 Firebase Console → 프로젝트 설정 → 내 앱(Web)의 `apiKey`·`appId`·`messagingSenderId`를 `env/app.dev.json`의 `FIREBASE_WEB_*`에 넣는다(공개값).
2. **Firebase Console > Authentication**
   - 사용자 1명 추가(본인 이메일).
   - 설정 > 사용자 작업에서 **"생성(가입) 사용 설정"을 끈다**(공개 가입 차단, 가능한 경우).
   - 승인된 도메인에 로컬 개발용 `localhost`가 있는지 확인한다.
3. **로컬 실행:** 웹 포트를 고정해야 CORS 허용 출처를 맞출 수 있다.
   ```
   flutter run -d chrome --web-port 5180 --dart-define-from-file=env/app.dev.json
   ```
   Workers와 함께 시험할 때:
   - `workers/.dev.vars`(git 제외)에 `ALLOWED_ORIGINS=http://localhost:5180`, `ALLOWED_UIDS`, `DATABASE_URL_API`를 넣는다.
   - `env/app.dev.json`의 `API_BASE_URL`을 `http://127.0.0.1:8787`로 둔다.
   - `DATABASE_URL_API`(`mb_api` 비밀번호)와 UID 등록은 다음 단계의 별도 승인 항목이다.
4. **다음 단계(별도 승인):** Firebase UID를 `mb_db:db users add <uid>`로 등록하고 `ALLOWED_UIDS`에 넣기, `mb_api` 비밀번호 발급, Workers 배포·`API_BASE_URL` 설정.

## 검증(2026-11-30)
| 항목 | 결과 |
|---|---|
| `flutter pub get` | firebase_core ^5.2.0, firebase_auth ^7.1.0, http ^1.6.0. 다른 Firebase 제품 패키지 없음 |
| `flutter analyze` | 문제 없음 |
| `flutter test` | 32/32(기존 4 + 인증 흐름 16 + API 클라이언트 10 + 상태 표시 등) |
| `flutter build web` | 성공. 번들에 `postgres://`, `neondb`, `npg_`, `DATABASE_URL`, 개인키, 서비스 계정 문자열 0건 |
| Workers | `tsc` 통과, vitest 62 통과(신규 CORS 6 + my-buffett-dev 기준 검증 1 포함), `mb_api` 실제 연결 10개는 비밀번호가 없어 건너뜀 |
| 실제 Firebase 초기화·로그인 | **미실행**: Web 설정값이 아직 없고, 계정이 아직 없음 |
