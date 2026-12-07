# Production API 연결 준비·검증 (2026-12-07) — 승인 대기

이번 작업은 GitHub Pages 앱 → Cloudflare 운영 API(`my-buffett-api`) → Neon 운영 DB 연결을 준비하고 검증하는 데까지다.
아키텍처(Flutter Web·Firebase Auth·Workers·Neon)는 바꾸지 않았다.

**하지 않은 것:**
- Worker 배포, Secret 등록
- Firebase·DB 변경, Pages 재배포

**DB 접근:** 운영 DB에는 READ ONLY 트랜잭션으로만 접속했다(소유자 1회, mb_api 여러 회). 쓰기는 0이다.

## 1. 기존 구성 조사

| 항목 | 확인 결과 |
|---|---|
| 운영 Worker | 이름 `my-buffett-api`, 설정 `workers/wrangler.prod.jsonc`, 진입점 `src/index.ts`.<br>Cloudflare 계정에는 아직 없다(404). 지금 있는 것은 `my-buffett-ingest` 하나이고, workers.dev는 꺼져 있다. |
| 공개 주소 | `workers_dev: true`. 계정 workers.dev 하위 도메인 기준 **예상 주소는 `https://my-buffett-api.pajussanai-c79.workers.dev`**.<br>최종 확정은 배포 출력으로 한다. |
| JWT 검증 (`src/firebase.ts`) | 검증 순서:<br>① 길이 ≤4096, 점 3부분 형식<br>② 헤더 alg=RS256만 허용. alg는 헤더가 아니라 서버가 정한다.<br>③ kid로 Google 공개 인증서를 선택. 캐시는 max-age를 따르고, 모르는 kid는 60초에 1회만 재조회한다.<br>④ `jwtVerify`로 다음을 확인: RS256, iss=`https://securetoken.google.com/<프로젝트>`, aud=`<프로젝트>`, exp(오차 30초), 필수 클레임 sub·iat·exp·auth_time<br>⑤ sub 1~128자, iat·auth_time이 미래가 아님 |
| UID | 토큰 `sub`에서만 추출한다.<br>본문·헤더·쿼리의 user_id/uid는 읽지 않는다. 검증 함수가 정한 키만 읽고, 업무 SQL에는 user_id를 넣지 않는다. |
| `ALLOWED_UIDS` | **필요하다.** `loadConfig`가 비어 있으면 설정 거부 → 인증 API는 500 `server_misconfigured`.<br>`authenticate`에서 정확히 일치(`Set.has`)해야 하고, 아니면 403 `not_allowed`이며 DB 호출이 없다.<br>DB의 `mb_begin_request(uid, auth_time, true)`도 `mb_private.app_user`를 따로 검사한다. 미등록·비활성은 28000 → 403, 폐기는 401. 2중 허용이다. |
| `DATABASE_URL_API` | 운영 Neon `mb_api` 역할(LOGIN). 소유자 주소(`DATABASE_URL_PROD`)와 같은 호스트·DB·`sslmode=require`·`channel_binding=require`이고, 사용자·비밀번호만 `mb_api`/`MB_API_PASSWORD`. |
| `mb_api` 권한 | 2026-12-07 적용한 최소 권한 그대로다(0008 목표와 같음, 0008 파일은 미적용). §3 참고. |
| CORS (`src/app.ts`) | `ALLOWED_ORIGINS`의 정확한 출처만 반사하고 `Vary: Origin`을 붙인다. credentials 헤더는 없다.<br>형식은 `https?://호스트[:포트]`만 받으므로 `*`·경로는 버려진다.<br>OPTIONS는 인증·DB 없이 204를 주고, 허용 출처일 때만 메서드(경로별)와 `authorization, content-type`, max-age 600을 돌려준다.<br>오류 응답에도 CORS를 붙인다. 그래야 앱이 오류 코드를 읽을 수 있다. |
| Flutter 연결 | `env/app.pages.json`의 `API_BASE_URL` → `ApiClient`. https만 허용하고, 끝 `/`·쿼리·사용자 정보가 있으면 미설정으로 본다.<br>헤더는 `authorization: Bearer <ID 토큰>`, `accept`, `content-type`. 401 token_expired/invalid_token이면 토큰을 강제 갱신해 1회 재시도한다.<br>현재 주소는 비어 있어 API를 호출하지 않는다. |
| 실패 동작 | 토큰 없음·형식 오류·서명·클레임 → 401, 허용 밖 UID → 403. 이 경우 DB 0회, 본문도 읽지 않는다.<br>인증서 조회 실패 → 503. 설정 누락 → 500 `server_misconfigured`(DB 0회). DB 연결 실패 → 503 `db_unavailable`.<br>권한 부족 등 SQLSTATE 오류 → 500 `db_error`. 응답에는 DB 메시지를 넣지 않는다. |

## 2. 이번 변경

- **`workers/wrangler.prod.jsonc`:** `ALLOWED_ORIGINS` = `https://pajussanai.github.io`(경로 없음).
- **`workers/test/wrangler-prod.test.ts`:** 운영 설정값 그대로 만든 처리기로 시험 6개를 추가했다.
  - Pages 출처 사전 요청
  - 유사 출처 8종 차단(http, 접미사, 다른 github.io, 다른 포트, `null`, workers.dev, localhost)
  - 운영 토큰 통과
  - 토큰 없음·형식 오류·DEV 프로젝트 토큰·허용 밖 UID·만료 거부(DB 0회)
  - 본문·헤더·쿼리의 다른 UID 무시
- **`workers/scripts/prod-secrets.mjs`(신규):**
  - `check`: 값은 메모리에서만 만든다. 운영 DB 지문 확인, ASCII·BOM 검사, 운영 DB 활성 사용자로 `ALLOWED_UIDS` 구성(READ ONLY), mb_api 실제 접속·속성·권한 점검을 한다.
  - `put --approve-prod`: Worker가 있는지 먼저 확인한 뒤 `wrangler secret bulk`에 JSON을 표준 입력(Buffer)으로 넘긴다. 파일·인자·출력에 값이 남지 않는다.
- **`workers/scripts/prod-smoke.mjs`(신규):** 배포 직후 점검 15항목. 쓰기·토큰 없이 health, 보안 헤더, CORS 허용·차단, 401·404를 확인한다.
- **`test/env_config_test.dart`:** workers.dev https 주소는 Pages 설정에서 통과하고, http·끝 `/`·쿼리는 설정 오류가 되는지 확인한다. 현재 Pages `API_BASE_URL`이 비어 있는지도 확인한다.

## 3. 보안 검증 결과

**인증(모의 인증서·모의 DB):**
- 기존 auth·app·keystore 시험 50여 개가 통과했다. 다루는 것: 서명 변조, 공격자 키, alg:none, HS256 혼동, 만료, 미래 iat·auth_time, iss·aud 불일치, sub·auth_time 누락, 모르는 kid, 키 교체, 대소문자·공백·접두 UID, 로그에 토큰·UID 없음.
- 위 운영 설정 시험 6개도 통과했다.

**운영 DB (READ ONLY):**
- `prod-secrets.mjs check`:
  - mb_api로 접속되고 read_only=on.
  - super·bypassrls·createrole·createdb·replication 모두 false.
  - 비공개 스키마·`ingest_log`·`schema_migrations` 읽기 불가. 시세 쓰기·CREATE 불가, TRUNCATE 가능한 표 0.
  - 활성 사용자 1명.
- API SQL 51개를 mb_api로 EXPLAIN했다(READ ONLY, 매개변수 NULL). **51/51 권한 통과.** 대조 4개(watchlist 삽입, ingest_log 읽기, price_daily 삭제, instrument 수정)는 42501이다.
- 격리:
  - user_id 표 20개 모두 RLS+FORCE+정책이 있다.
  - mb_api가 컨텍스트 없이 조회하면 0행.
  - 본인 컨텍스트에서 다른 사용자 행은 0. 다만 **운영 사용자 데이터가 아직 0행이라 형식 확인에 그친다.** 데이터가 있는 격리 검증은 DEV 보안 시험이 맡는다.
  - 미등록 UID는 28000.
  - `set_config`로 컨텍스트를 위조하면 `mb_current_user()`=NULL, 0행.

**CORS:**
- 시험과, 운영 설정을 로컬 workerd(`wrangler dev`, Secret 없음)로 실행한 smoke 점검이 **15/15** 통과했다.
- Secret이 없을 때 인증 API는 500 `server_misconfigured`로 안전하게 실패함을 확인했다.

**Firebase (읽기만):**
- 이메일/비밀번호 로그인 켜짐, 익명 꺼짐.
- 승인된 도메인 = `localhost`, `my-buffett-prod.firebaseapp.com`, `my-buffett-prod.web.app`. **`pajussanai.github.io` 없음.**
- 브라우저 API 키 제한은 확인하지 못했다. API Keys API가 꺼져 있고, 켜지 않았다.

## 4. 시험 결과

| 명령 | 결과 |
|---|---|
| `cd workers && npx tsc --noEmit -p .` | 오류 0 |
| `cd workers && npx vitest run` | 13 파일, **192/192**(이전 186 + 6) |
| `npx wrangler deploy --dry-run -c wrangler.prod.jsonc` | 305.84 KiB, 바인딩 `FIREBASE_PROJECT_ID=my-buffett-prod`, `ALLOWED_ORIGINS=https://pajussanai.github.io` |
| 로컬 workerd + `node scripts/prod-smoke.mjs http://127.0.0.1:8799` | 15/15 |
| `node scripts/prod-secrets.mjs check` | 통과(READ ONLY) |
| API SQL EXPLAIN(mb_api, READ ONLY) | 51/51, 대조 4/4 거부 |
| `flutter analyze` / `flutter test` | 문제 없음 / **69/69** |
| mb_core `dart test` / mb_db `dart analyze` | 39/39 / 문제 없음 |
| Pages 빌드(`--base-href /my-buffett/`) + `check-web-build` | 통과(운영 프로젝트만, HTTP 200 14) |
| `node tool/check-repo-secrets.mjs` | 264개 통과 |

## 5. 사용자 직접 작업

1. **Firebase Console** → 프로젝트 `my-buffett-prod` → Build › Authentication → Settings 탭 → Authorized domains → **Add domain** → `pajussanai.github.io`.
   - 이메일/비밀번호 로그인은 이 목록 없이도 동작할 수 있지만, 운영 도메인 관리와 향후 OAuth·이메일 링크를 위해 등록한다.
2. **(선택) Google Cloud Console** → `my-buffett-prod` → APIs & Services › Credentials → Browser key → Application restrictions = Websites.
   - 넣을 값: `https://pajussanai.github.io/*`, 그리고 Firebase Hosting 도메인.
   - API restrictions는 Identity Toolkit·Token Service만 둔다.
   - 키는 원래 공개값이라 필수는 아니고, 남용 방지용이다.

Cloudflare Console에서 할 일은 없다. 배포·Secret은 아래 승인 후 CLI로 한다.

## 6. 운영 변경 목록 (승인 필요, 아직 실행 안 함)

| 순서 | 작업 | 영향 |
|---|---|---|
| 1 | `cd workers && npx wrangler deploy -c wrangler.prod.jsonc` | 새 Worker `my-buffett-api` 생성, workers.dev 공개.<br>Secret 등록 전에는 인증 API가 500으로 막힌다(DB 접속 없음). 수집 Worker·Cron은 영향 없음. |
| 2 | `node scripts/prod-secrets.mjs put --approve-prod` | Secret `DATABASE_URL_API`·`ALLOWED_UIDS` 등록(Worker 새 버전).<br>새 비밀번호를 만들지 않고 기존 `MB_API_PASSWORD`를 쓴다. |
| 3 | `node scripts/prod-smoke.mjs <배포 주소> --expect-configured` | 읽기만 한다. 토큰 없는 요청 401 등. |
| 4 | `env/app.pages.json`의 `API_BASE_URL` = 배포 주소. `test/env_config_test.dart`의 "비어 있음" 기대값 갱신 → 커밋·푸시 | GitHub Pages 재배포. 앱이 운영 API를 호출하기 시작한다. |
| 5 | 사용자가 Pages에서 로그인해 `/auth/me` 확인 | 운영 DB에는 `mb_begin_request` 컨텍스트 설정만 한다.<br>데이터 쓰기는 사용자가 화면에서 입력할 때만 일어난다. |

- **운영 DB 접근 범위:** mb_api 권한 안(RLS로 본인 행만). 스키마·권한 변경은 없다.
- **무료 한도:** Workers Free(일 10만 요청, CPU 10ms). 개인 1인 사용이라 여유가 있다.

## 7. 커밋 상태

변경은 로컬 커밋까지만 했고, **푸시하지 않았다.** 푸시하면 main 워크플로가 Pages를 다시 배포하므로, 운영 배포 승인 범위에 포함해 함께 진행한다.

## 8. 운영 배포 결과 (2026-12-07, 사용자 승인 후)

| 순서 | 결과 |
|---|---|
| 사전 확인 | Firebase 승인 도메인에 `pajussanai.github.io` 등록 확인(읽기). 운영 DB 지문 일치, mb_api 권한 점검 통과. 작업 트리 깨끗. |
| 1. Worker 배포 | `my-buffett-api` 생성. 주소(배포 출력): `https://my-buffett-api.pajussanai-c79.workers.dev`. 바인딩은 공개 변수 2개뿐. |
| Secret 등록 전 점검 | 15/15(인증 API는 500 `server_misconfigured`로 안전하게 실패). |
| 2. Secret 등록 | `ALLOWED_UIDS`, `DATABASE_URL_API` (이름만 확인. 값은 표준 입력 Buffer로 전달, 출력 없음). |
| 3. 배포 후 점검 | `--expect-configured` 15/15. |
| 4. Pages 연결 | `env/app.pages.json` `API_BASE_URL` = 위 주소. 시험 기대값 갱신. |
| 수집 Worker | `my-buffett-ingest` 수정 시각·Cron 4개·Secret 이름 3개 모두 배포 전과 같음. |
