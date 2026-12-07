# Phase 5-3 Firebase UID ↔ Neon·Workers 연결

작성일: 2026-11-30 · 상태: **로컬 통합 완료(2026-11-30).** Firebase 로그인 → Workers(로컬) JWT 검증·허용 UID → Neon(`mb_api`, RLS) → 설정 화면 "허용됨", 로그아웃·재로그인까지 사용자 확인.
정리도 끝났다: Workers 종료, `mb_api` NOLOGIN·PASSWORD NULL, `MB_API_PASSWORD`와 `workers/.dev.vars` 삭제. Firebase 사용자와 Neon `app_user`(활성 1명)는 유지한다. 공개 배포·Cloudflare Secret·운영 변경은 없다.

## 로컬 개발 재실행 최소 절차
`mb_api` LOGIN과 비밀번호는 개발하는 동안만 켠다. 각 단계는 값을 출력하지 않는다. 비밀번호·Secret은 이 문서에 적지 않는다.

```bash
cd /c/src/my_buffet
N=/c/src/my_buffet/.tools/node/node.exe

# 1) 새 mb_api 비밀번호(env/db.dev.env 에만) → LOGIN 켜기
$N workers/scripts/mb-api-password.mjs create
dart run mb_db:db roles --env dev                 # mb_api 만 LOGIN(MB_INGEST_PASSWORD 는 넣지 않음)

# 2) 앱(개발) 설정 → 계정 → Firebase UID 복사 버튼을 누른 뒤 .dev.vars 생성(UID 는 클립보드로만 전달)
powershell.exe -NoProfile -Command Get-Clipboard | $N workers/scripts/dev-vars.mjs

# 3) 로컬 Workers(127.0.0.1:8787) — 별도 터미널
cd workers && PATH="/c/src/my_buffet/.tools/node:$PATH" npm run dev

# 4) 앱(env/app.dev.json 의 API_BASE_URL = http://127.0.0.1:8787, 웹 포트는 CORS 허용 출처와 같은 5180)
flutter run -d chrome --web-port 5180 --dart-define-from-file=env/app.dev.json
```

끝나면 정리한다(개발 DB 의 등록 사용자·데이터는 그대로 둔다):
```bash
# Workers 터미널에서 Ctrl+C
# mb_api LOGIN 끄기 + 서버 비밀번호 삭제(소유자). 예: Neon SQL Editor 또는 소유자 연결로
#   ALTER ROLE mb_api WITH NOLOGIN PASSWORD NULL;
$N workers/scripts/mb-api-password.mjs remove
rm -f workers/.dev.vars
```
참고:
- `app_user`에 활성 사용자가 이미 있으므로 `users add`는 다시 하지 않는다. UID를 바꿀 때만 `users rotate`를 쓴다.
- 등록된 사용자가 있는 동안은 `mb-api-e2e-fixture setup`이 멈춘다(실제 사용자 보호).

---

아래는 실행 전(같은 날) 점검·계획 기록이다.

## 1. 현재 상태(2026-11-30 확인)
| 항목 | 상태 |
|---|---|
| Firebase | `my-buffett-dev` Web 설정이 `lib/firebase_options.dart`에 들어 있음(공개값). 실제 로그인 성공(사용자 보고) |
| 앱 | `API_BASE_URL`이 비어 있음 → 서버를 호출하지 않음. 설정 화면에는 이메일만 보이고 UID는 보이지 않음. `env/app.*.json`의 `FIREBASE_WEB_*` 키는 이제 쓰이지 않음(값이 비어 있어도 무해) |
| Neon(dev) | 마이그레이션 0001~0005. `mb_private.app_user` 0명(활성 0, e2e 0), 사용자 데이터 0행. `mb_api`·`mb_ingest` NOLOGIN |
| `app_user` 제약 | `uid` 기본키(1~128자), `status` ∈ {active, disabled, deleted}, `revoked_after ≥ 0`, **`app_user_one_active`: 활성은 최대 1명** |
| Workers 설정 | `FIREBASE_PROJECT_ID="my-buffett-dev"`, `ALLOWED_ORIGINS=""`, **`workers_dev=false`**(이대로 배포하면 공개 URL 없음), `ALLOWED_UIDS`·`DATABASE_URL_API`는 Secret(아직 없음). `workers/.dev.vars` 없음 |
| Cloudflare | `wrangler whoami` → 로그인 안 됨(계정·Worker 없음) |

## 2. UID 확인 방법
1. **(권장) Firebase Console → Authentication → 사용자** 표의 "사용자 UID" 열에서 복사한다. 이메일이 로그인한 계정과 같은지, 사용자가 1명뿐인지도 함께 확인한다.
2. 브라우저 개발자 도구 → Application → IndexedDB → `firebaseLocalStorageDb` → 값의 `uid`. **같은 레코드에 액세스·갱신 토큰(`stsTokenManager`)이 있으므로 화면 공유·캡처·복사를 하지 않는다.** 1번을 권한다.
3. (선택, 코드 변경 필요) 설정 > 계정 카드에 UID를 표시. 이번 단계에서는 하지 않았다.

참고: Workers의 `/auth/me`는 허용 목록과 DB 등록을 통과해야 UID를 돌려주므로, 등록 전에는 확인 수단이 되지 않는다(403).

## 3. 연결 순서
| # | 작업 | 하는 사람 | 승인 | 되돌리기 |
|---|---|---|---|---|
| 0 | UID 확인(§2) | 사용자 | 불필요 | — |
| 1 | Neon dev `app_user` 등록 | Claude(CLI) | **필요**(DB 데이터 변경) | `users disable <UID>` 또는 데이터가 없을 때 행 삭제 |
| 2 | `mb_api` 배포용 비밀번호 발급·LOGIN | Claude(CLI) | **필요**(역할 변경·자격 증명 발급) | `ALTER ROLE mb_api NOLOGIN PASSWORD NULL` |
| 3 | 로컬 통합 확인(`wrangler dev` + Flutter) | Claude·사용자 | **필요**(로컬 비밀값 파일 생성) | `.dev.vars` 삭제 |
| 4 | Cloudflare 가입(Free)·`wrangler login` | **사용자**(브라우저) | 사용자 판단 | — |
| 5 | `workers_dev: true`(또는 라우트), `ALLOWED_ORIGINS` 결정 | Claude(코드) | **필요**(공개 URL 생성) | 설정을 되돌리고 재배포 |
| 6 | `wrangler deploy` | Claude 또는 사용자 | **필요**(배포) | `wrangler delete` 또는 이전 버전으로 롤백 |
| 7 | Secret `ALLOWED_UIDS`·`DATABASE_URL_API` 등록 | 사용자 권장(값 직접 입력) | **필요** | `wrangler secret delete` |
| 8 | 앱 `API_BASE_URL` 설정, Firebase 승인된 도메인에 앱 호스팅 도메인 추가 | Claude·사용자 | **필요**(앱 설정·Firebase 설정) | 값 비우기 |

### 1. Neon 등록
명령(2026-11-30 갱신). UID를 명령 인수로 쓰지 않고 클립보드에서 표준 입력으로 넘긴다. 그래서 셸 기록에 남지 않는다. 출력은 앞 6자…뒤 4자(길이)만 보인다.
```
# 앱(개발) 설정 > 계정 > Firebase UID 의 복사 버튼으로 클립보드에 넣은 뒤
powershell.exe -NoProfile -Command Get-Clipboard | dart run mb_db:db users add - --dry-run --env dev   # 점검만
powershell.exe -NoProfile -Command Get-Clipboard | dart run mb_db:db users add - --env dev             # 등록(승인 후)
dart run mb_db:db users list --env dev      # 확인: 1명, active
```
`add`는 등록 전에 항상 읽기 전용 점검을 한다. 형식(1~128자, 공백·제어·비ASCII 없음, 시험 접두어 아님), 같은 UID 없음, 활성 0명, 시험 사용자 0명, 0005 적용을 확인하고, 하나라도 어긋나면 등록하지 않는다.
CLI가 실행하는 SQL(소유자, 매개변수 바인딩):
```sql
insert into mb_private.app_user (uid, status) values ($1, 'active');
-- 확인
select uid, status, revoked_after from mb_private.app_user;
```
실행 전 검증:
- `status --env dev`로 0001~0005가 적용된 개발 DB인지 확인한다(운영 주소 키가 없는지도).
- `app_user`가 0명이고, 활성 0명, `e2e-test-%` 0명인지 확인한다. 이미 활성이 있으면 등록이 23505로 실패한다(의도된 제약).
- UID는 Console 값과 정확히 일치해야 한다. Firebase UID는 보통 영숫자 28자이고, 앞뒤 공백이 없어야 한다.

위험:
- 오타가 나면 앱에 "미등록"(403 `account_unavailable`)으로 나온다. `disable` 후 다시 등록한다.
- 등록 후에는 **활성 1명 제약** 때문에 `mb-api-e2e-fixture setup`이 멈춘다(실제 사용자 보호). 다시 시험하려면 별도 절차가 필요하다.

### 2. `mb_api` 배포용 자격 증명
- Phase 5-1과 같은 방식이다. 256비트 비밀번호를 `env/db.dev.env`(git 제외)의 `MB_API_PASSWORD`에 기록하고, `dart run mb_db:db roles --env dev`로 LOGIN을 켠다.
- **Phase 5-1 시험 때와 다른 새 값**을 쓴다.
- `DATABASE_URL_API`는 개발 DB 주소의 사용자·비밀번호를 `mb_api`·새 비밀번호로 바꾼 값이다. 화면에 출력하지 않고, 파일 간 복사도 스크립트로 한다.
- 위험: LOGIN이 켜지는 순간부터 인터넷에서 접속할 수 있다(Free는 IP 제한 없음). 노출 범위는 RLS로 막혀 활성 사용자 1명의 데이터와 공용 표 읽기로 한정된다.

### 3. 로컬 통합 확인(배포 전 권장)
- `workers/.dev.vars`(git 제외 확인: `workers/.gitignore`)에 다음 값을 스크립트로 기록한다(출력하지 않음):
  - `ALLOWED_UIDS=<UID>`
  - `DATABASE_URL_API=<mb_api 주소>`
  - `ALLOWED_ORIGINS=http://localhost:5180`
- 실행:
  ```
  cd workers && npm run dev                      # wrangler dev --local, http://127.0.0.1:8787
  # env/app.dev.json: "API_BASE_URL": "http://127.0.0.1:8787"
  flutter run -d chrome --web-port 5180 --dart-define-from-file=env/app.dev.json
  ```
- 기대 결과:
  - 설정 > 계정 > 데이터 접근: **허용됨**
  - 허용 목록에서 빼면 **허용 안 됨**
  - 로그아웃(모든 기기) 후 재로그인 정상

### 4~7. Cloudflare(사용자 작업 포함)
1. Cloudflare 가입(Free). 가입 화면에서 **카드 요구 여부를 확인**한다. 요구하면 중단하고 다시 판단한다.
2. `npx wrangler login`: 브라우저 인증은 **사용자가 직접** 한다.
3. URL을 정한다.
   - `wrangler.jsonc`의 `workers_dev`를 `true`로 바꾸면 `https://my-buffett-api.<계정 하위 도메인>.workers.dev`가 생긴다. 계정 하위 도메인은 대시보드에서 정한다.
   - 사용자 도메인이 있으면 라우트를 쓸 수도 있다.
4. `ALLOWED_ORIGINS` 정하기(공개값): 앱을 호스팅할 출처(예: GitHub Pages `https://<계정>.github.io`)를 넣는다. 로컬 개발 출처는 운영 설정에 넣지 않고 `.dev.vars`로만 쓰기를 권한다.
5. `npx wrangler deploy`
   - Secret이 없는 첫 배포는 인증 API가 500 `server_misconfigured`로 **안전하게 실패**한다(DB 호출 없음).
6. `npx wrangler secret put ALLOWED_UIDS`, `npx wrangler secret put DATABASE_URL_API`
   - 값은 **대화형 입력**으로 넣는다(명령 인수·셸 기록에 남지 않음).
   - 문서: Secret 등록은 새 버전을 만들어 **즉시 배포**한다.
7. 확인:
   - `/health` 200
   - 토큰 없는 `/auth/me` 401
   - 앱(`API_BASE_URL`=Worker URL)에서 "허용됨"

### 8. 앱 설정
- `env/app.dev.json`의 `API_BASE_URL`을 Worker URL(https)로 둔다.
- 앱을 웹에 호스팅하면 Firebase Console → Authentication → 설정 → 승인된 도메인에 그 도메인을 추가한다.

## 4. 결정이 필요한 사항
- **환경 구분:** 지금 Firebase `my-buffett-dev`와 Neon dev 하나뿐이다. 배포할 Worker를 "dev API"로 볼지, 운영용(Neon `my-buffett-prod`, 별도 Firebase 프로젝트)을 따로 만들지 정해야 한다. 실제 투자 데이터를 넣기 전에 정하는 것을 권한다.
- **(선택) Firebase 브라우저 API 키 제한:** Google Cloud Console에서 HTTP 리퍼러로 제한(무료). 키는 공개값이지만 남용을 줄인다.
- **(선택) 설정 화면에 UID 표시**(코드 변경).
