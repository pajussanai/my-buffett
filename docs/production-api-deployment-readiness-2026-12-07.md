# Production API 배포 준비 점검 및 UID 등록 — 2026-12-07

대상: Firebase `my-buffett-prod`, Neon Production DB(지문 `f7e64bb4`), API Worker `my-buffett-api`(**배포하지 않음**)
이 문서에는 비밀번호·연결 문자열·API 키를 적지 않는다. UID는 앞 6자…뒤 4자로만 적는다.

## 최종 판정: **배포 준비 미완료 — 코드·인증·DB는 준비됨, 배포 설정 3가지가 미확정**

| 영역 | 상태 |
|---|---|
| Firebase 운영 인증(이메일/비밀번호), 운영 사용자 | 준비됨 |
| 운영 UID 등록(DB 허용 사용자) | **완료** |
| 토큰 검증·UID 허용·데이터 격리 코드 | 문제 없음(취약점 발견 없음) |
| 운영 DB `mb_api` 권한 ↔ API SQL | 일치(51문장 전부 통과, 대조 4건 거부) |
| 배포 설정 | **미확정**: ① 웹 호스팅 주소(→ CORS·`API_BASE_URL`) ② Cloudflare Secret 2개(`DATABASE_URL_API`·`ALLOWED_UIDS`) 미등록 ③ `wrangler.jsonc` 운영 값(현재 dev) |

API Worker를 지금 배포하면 Secret이 없어 설정 검사(`loadConfig`)가 실패한다. 그러면 모든 인증 API가 500을 돌려준다(안전하게 실패). 그래도 배포는 위 3가지를 정한 뒤에 한다.

## 1. UID 등록 결과

### 허용 UID 구조(조사)
API는 두 단계로 확인한다. 둘 다 통과해야 사용자 데이터에 접근할 수 있다.
1. **Worker(`workers/src/app.ts`)**
   - Firebase ID 토큰을 검증한다(§2).
   - 토큰의 `sub`(UID)가 Secret `ALLOWED_UIDS`에 있어야 한다(`Set.has`, 정확히 같은 문자열). 없으면 403 `not_allowed`이고 DB를 호출하지 않는다.
2. **DB(`mb_begin_request`, 엄격 모드)**
   - `mb_private.app_user`에서 UID가 `active`이고, 토큰의 `auth_time`이 `revoked_after`보다 뒤여야 한다.
   - 아니면 28000으로 트랜잭션 전체가 중단된다. 활성 사용자는 DB 제약으로 1명뿐이다.

### 이번에 한 일
- **Firebase 확인(Google 관리 API 읽기 전용, 이메일 비표시)**
  - UID `YOLHV1…WJx1`(28자)은 `my-buffett-prod`에 있다. 제공업체는 password, 사용 중지 아님, 생성 2026-12-07 01:36 UTC.
  - 같은 UID는 `my-buffett-dev`에 **없다**. 운영 프로젝트에서 발급된 계정이 맞다.
  - 이메일 인증 여부는 false다(참고, 아래 §2 관찰).
- **운영 Auth 설정 확인**
  - 이메일/비밀번호 켜짐(`passwordRequired`=true → 이메일 링크 방식 아님).
  - 익명·전화·외부 제공업체(Google 등) 모두 꺼짐.
  - 하위 유형 `FIREBASE_AUTH`(Identity Platform 업그레이드 없음).
- **DB 등록(Production만)**: `dart run mb_db:db users add - --env prod --confirm-prod`
  1. `--dry-run`: 지문 `f7e64bb4`, 같은 UID 0건, 활성 사용자 0명, 시험 사용자 0명, 마이그레이션 0001~0007 → 통과.
  2. 실행: `등록: YOLHV1…WJx1 (28자) (active)`.
  3. `users list`: 1명, active, 폐기시각 0.
  - 참고: PowerShell 파이프로 UID를 넘기면 앞에 BOM 바이트가 붙는다. 그래서 첫 dry-run이 "비ASCII 문자"로 거부됐다(등록 없음). Node가 표준 입력에 ASCII 바이트를 직접 쓰는 방식으로 다시 했다. 12/4 Secret BOM 문제와 같은 원인이다.
- **DB에서 UID 판정 확인(`mb_api` 접속, READ ONLY)**

| 입력 | 결과 |
|---|---|
| 등록 UID | `ok`, `mb_current_user()` = 등록 UID |
| 빈 UID · 임의 UID(28자) · 대소문자만 다름 · 앞뒤 공백 · 한 글자 다름 · 앞 20자만 | 모두 28000 거부(`unknown`) |
| 요청 컨텍스트 없음 | `mb_current_user()` NULL, 사용자 표 0행 |

- **Worker `ALLOWED_UIDS`**: Cloudflare Secret이라 이번에는 **등록하지 않았다**(지시). 값은 위 UID 하나다. 배포 단계에서 Node 표준 입력 방식으로 등록한다(§7).
- **DEV**: 허용 UID(`workers/.dev.vars`, 개발 DB `app_user`) 변경 없음.
- **노출**: 실제 UID는 프로젝트 파일·시험 코드·로그에 없다(검색 확인). 시험은 같은 형식의 가상 UID를 쓴다. API 로그 필드(`LogFields`)에는 UID가 없고, CLI 출력은 가린 값만 보여 준다.

## 2. Firebase 인증 검증 결과(코드 조사 + 시험)

| 항목 | 구현(`workers/src/firebase.ts`·`keystore.ts`·`app.ts`) | 시험 |
|---|---|---|
| 서명 | RS256만 허용(헤더 alg 불신). kid로 Google 공개 인증서(`securetoken@system`)를 골라 검증. 인증서 캐시는 max-age 기준, 모르는 kid면 한 번 다시 받음 | 서명 변조·다른 키·alg:none·HS256 혼동·kid 위장 → 401 |
| 발급자(iss) | `https://securetoken.google.com/<FIREBASE_PROJECT_ID>` | 다른 프로젝트 → 401 |
| audience | `<FIREBASE_PROJECT_ID>` | 다른 aud → 401 |
| 운영 프로젝트 | 설정 `FIREBASE_PROJECT_ID`=`my-buffett-prod`일 때 | **신규**: 운영 토큰만 200. dev 토큰, iss만 운영·aud만 운영인 토큰, 시험 프로젝트 토큰 → 401 |
| 만료 | exp(허용 오차 30초), 미래 iat·auth_time 거부, 필수 클레임 sub·iat·exp·auth_time | 만료 → 401 `token_expired`(운영 설정에서도 확인) |
| 허용 UID | `allowedUids.has(sub)`(정확 일치) | **신규**: 대소문자·앞뒤 공백·한 글자·앞부분·임의 UID → 403, 빈 sub → 401, 모두 DB 0회 |
| 허용 UID 설정 | 비어 있음·공백·쉼표만·128자 초과면 `loadConfig`=null → 500, DB 0회 | **신규** |
| 본문·헤더의 UID | 업무 SQL에 `user_id`를 넣지 않는다. 컨텍스트는 토큰 UID로만 만든다 | 본문 `user_id`/`uid`, `X-User-Id` 헤더, 쿼리 문자열 → 무시(DB에는 토큰 UID만) |
| 실패 시 DB | 설정·토큰·UID 단계 실패 시 본문도 읽지 않고 DB 호출 0 | 기존 시험 |

관찰(취약점 아님, 참고):
- **이메일 인증 미강제**: 토큰의 `email_verified`는 보지 않는다. 운영 사용자도 미인증 상태다. 허용 UID 두 단계가 있어 다른 계정은 접근할 수 없으므로 위험은 낮다. 원하면 Console에서 이메일 인증을 해 둔다.
- **UID 위임 잔여 위험(0005 문서화)**: `mb_api` 비밀번호를 가진 쪽은 등록된 UID로 `mb_begin_request`를 부를 수 있다. 1인 앱이고 비밀번호는 `env/db.prod.env`와 향후 Worker Secret에만 있다.

## 3. 사용자 데이터 격리 결과

| 방어 | 내용 | 확인 |
|---|---|---|
| RLS | 사용자 표 20개 모두 ENABLE·FORCE RLS. `mb_api` 정책 4개(조회·삽입·수정·삭제)가 `user_id = mb_current_user()` | 카탈로그(운영) |
| 컨텍스트 위조 방지 | `mb_current_user()`는 `mb.ctx_sig`(비공개 `ctx_key`로 만든 HMAC)가 맞을 때만 UID를 돌려준다. `mb_api`는 `ctx_key`·`ctx_sig`에 접근할 수 없다 | 42501(운영, 이전 단계) |
| 소유자 기본값 | `user_id` 기본값 = `mb_current_user()`. API SQL은 `user_id`를 쓰지 않는다 | 코드 |
| IDOR(남의 id) | 조회·수정·삭제는 `where id = $1`이어도 RLS 때문에 0행 → 404. 남의 계좌·자산 참조는 복합 외래 키(`(id, user_id)`)로 23503 → 400 | 기존 단위 시험(resources·instruments), 개발 DB 실제 시험(phase72-real 등) |
| 소유권 이동 | `user_id`를 다른 값으로 바꾸기: RLS WITH CHECK로 거부 | mb_db security_test |
| 공용 표 | 시세·환율·종목은 사용자 정보가 없고 읽기만 | 권한(§4) |

결론: 사용자 간 접근 경로가 없다. 취약점은 발견되지 않았다.

**CORS**
- `ALLOWED_ORIGINS`는 정확한 출처만 받는다(`https?://호스트[:포트]`).
- `*`·와일드카드·`null`은 버려진다. 비어 있으면 CORS 헤더를 붙이지 않는다(브라우저 차단).
- 현재 `wrangler.jsonc`는 `ALLOWED_ORIGINS: ""`다. 전체 허용 없음.
- 신규 시험: `''`·`*`·`https://*.example.com`·`null` → 허용 헤더 없음.

## 4. DB 권한 일치 여부(운영 `mb_api`)

- 연결: 모든 확인에서 지문 `f7e64bb4`. `mb_api` 접속은 LOGIN true, SUPERUSER·CREATEROLE·CREATEDB·REPLICATION·BYPASSRLS·INHERIT 모두 false.
- **API SQL 호환성**
  - API 모듈의 SQL 51개(resources 21·planning 19·holdings 2·instruments 4 등 + app.ts 3)를 `mb_api`로 `EXPLAIN`했다.
  - 방식: READ ONLY 트랜잭션, 등록 UID로 `mb_begin_request` 뒤, 매개변수는 NULL. EXPLAIN은 실행·쓰기 없이 권한만 검사한다.
  - 결과: **51개 전부 통과**.
  - 대조(회수한 권한): watchlist 삽입·price_daily 삭제·instrument 수정·ingest_log 읽기 → **모두 42501**. 시험 방법이 권한 부족을 실제로 잡아낸다는 뜻이다.
- 시장 가격·환율·종목·출처 표: SELECT만(수정 시도 42501).
- `ingest_log`·`schema_migrations`·`mb_private`: 차단(42501, 이전 단계 접속 시험 포함).
- API가 쓰지 않는 표 10개: 권한 없음.
- 트리거 경로: txn 수정 → txn_revision 삽입(INSERT·시퀀스 USAGE 있음). 계획 예산·잠금 트리거는 monthly_plan·plan_item을 읽는다(SELECT 있음).

### DEV와 Production 권한 차이(둘 다 카탈로그 읽기 전용 확인)
| 항목 | DEV(`d57e952c`) | Production(`f7e64bb4`) |
|---|---|---|
| `mb_api` LOGIN | false | **true** |
| `mb_ingest` LOGIN | false | true(7-3.6e) |
| price_daily·settings_history·risk_policy·monthly_plan | SIUD | **SIU** |
| target_allocation | SIUD | **SID** |
| txn_revision | SI | **I** |
| 사용하지 않는 10개 표 | SIUD | **없음** |
| 나머지 표·함수 실행·시퀀스·스키마 권한·RLS·정책 | 같음 | 같음 |

이 차이는 마이그레이션 0008(§6)을 DEV에 적용하면 없어진다(LOGIN 차이는 의도된 것으로 남음).

## 5. `.gitignore` 변경

- 추가: 서비스 계정 키·개인키·인증서 패턴.
  - `*-firebase-adminsdk-*.json`, `*service-account*.json`, `*service_account*.json`, `*serviceAccount*.json`
  - `*.pem`, `*.key`, `*.p8`, `*.p12`, `*.pfx`, `*.jks`, `*.keystore`, `*.crt`, `*.cer`, `*.der`
  - `id_rsa*`, `id_ecdsa*`, `id_ed25519*`
- 기존 규칙은 모두 그대로다.
- 추적 상태 영향: 프로젝트(의존성·빌드·도구 폴더 제외)에 위 패턴에 맞는 파일이 **0개**라 새로 무시되는 파일이 없다.
  - 시험 키 픽스처는 `workers/test/fixtures/keys.ts`(.ts)다. 생성 임시 파일은 이미 `test/fixtures/.tmp-gen/`로 무시되고 있다.
- 검증: 임시 저장소에 같은 .gitignore를 두고 `git check-ignore`로 확인했다(이 폴더는 아직 Git 저장소가 아님).
  - 키 예시 12종이 모두 무시된다.
  - `lib/firebase_options.dart`·`env/app.*.json`(공개값)·`keys.ts`·`keystore.ts`·`pubspec.yaml`·`firebase.json`·`web/index.html`은 계속 추적된다.
  - 비밀값 파일(`env/db.*.env`·`workers/.dev.vars`)도 계속 무시된다.

## 6. 마이그레이션 0008 초안

- 파일: `db/drafts/0008_mb_api_least_privilege.sql`. **`db/migrations`가 아니어서 적용 대상이 아니다.** DEV·Production에 적용하지 않았다.
- **내용:** 권한 전용. mb_api 표 권한만 다룬다. 표·열·색인·함수·RLS·정책·데이터·`mb_ingest`는 그대로다.
- **방식:** 선언형.
  - 대상 26개 표에서 `mb_api` 권한을 `REVOKE ALL`(열 권한 포함)한 뒤 목표 권한만 `GRANT`한다. 한 트랜잭션(마이그레이터가 파일마다 트랜잭션)이다.
  - 마지막 자체 검증: 스키마의 모든 표에서 `mb_api` 실제 권한이 목표와 같은지 본다. TRUNCATE·REFERENCES·TRIGGER도 없어야 한다. 역할 속성과 스키마 CREATE 없음도 확인한다. 다르면 예외 → 전체 취소.
- **0005·0007 재실행 문제:** 마이그레이터는 적용된 파일을 다시 실행하지 않는다. 새 DB를 처음부터 만들면 0005·0007이 넓은 권한을 주지만, 0008이 바로 뒤에서 목표 상태로 좁힌다.
- **재실행 안전:** 여러 번 실행해도 결과가 같다(회수 후 같은 권한 부여). 운영은 이미 목표 상태라 적용해도 권한이 바뀌지 않고, `schema_migrations`에 0008이 기록되어 DEV·운영 목록이 같아진다.
- **롤백:** 초안 머리 주석에 0005·0007 상태로 되돌리는 `GRANT` 문이 있다. 데이터 변경 없이 즉시 되돌릴 수 있다.

### 검토 결과
| 검토 | 결과 |
|---|---|
| 목표 권한 = 운영 실제 권한 | 운영 카탈로그(SELECT만)와 비교했다. 26개 표 **불일치 0** |
| 목표 권한 = API 필요 권한 | 위 §4 EXPLAIN 51개 통과(운영이 같은 권한) |
| 트리거·외래 키 영향 | 회수 표는 자기 표의 트리거만 참조한다. 외래 키 검사·연쇄 삭제는 소유자 권한 → 영향 없음 |
| 개발 스크립트 영향 | `workers/scripts/e2e-*.mjs`는 소유자 주소를 쓴다 → 영향 없음 |
| **시험 영향(옮길 때 수정 필요)** | `packages/mb_db/test/security_test.dart` "mb_api 실제 CRUD"가 `mb_api`로 사용자 표 20개 전부와 txn_revision을 조회한다 → 0008 뒤 42501. 초안 주석에 수정 방법을 적었다 |
| **문법 검증** | **하지 못함.** DEV에서 READ ONLY 트랜잭션으로 초안을 실행해 문법만 확인하려 했으나, DEV 적용 금지 범위와 겹쳐 실행이 차단됐다. 옮기는 승인 단계에서 mb_db 시험(임시 스키마에 전체 마이그레이션 적용 후 삭제)으로 확인해야 한다 |

## 7. API Worker Production 설정 현황(변경 없음, 정리만)

| 항목 | 운영 값 | 현재 상태 |
|---|---|---|
| Worker 이름 | `my-buffett-api` | 미배포. `workers_dev:false`·`preview_urls:false`·로그 꺼짐 |
| `FIREBASE_PROJECT_ID`(공개 변수) | `my-buffett-prod` | `wrangler.jsonc`에는 아직 `my-buffett-dev`. 배포 단계에서 운영 설정으로 분리 필요. 그대로 배포하면 운영 토큰이 모두 401이다(안전한 쪽 실패) |
| DB 계정 | `mb_api`(LOGIN, 최소 권한) | 준비됨. 비밀번호는 `env/db.prod.env`의 `MB_API_PASSWORD` |
| `DATABASE_URL_API`(Secret) | `mb_api` 주소(소유자 주소 금지) | **미등록** |
| `ALLOWED_UIDS`(Secret) | 운영 UID 1개(`YOLHV1…WJx1`) | **미등록**(DB `app_user`에는 등록됨) |
| `ALLOWED_ORIGINS`(공개 변수) | 운영 웹 주소 | **미확정**(현재 빈 값 → CORS 헤더 없음) |
| 앱 `API_BASE_URL`(`env/app.prod.json`) | Worker 운영 주소 | **미확정**(빈 값 → 앱이 API를 부르지 않음) |
| 앱 Firebase 설정 | `prodWeb`(`my-buffett-prod`) | 준비됨(이전 단계) |
| Firebase 승인된 도메인 | 운영 웹 주소 추가 | 미확정 |

미확정 항목은 채우지 않았다.

## 8. 시험 결과

| 시험 | 결과 |
|---|---|
| Worker 단위 시험(`vitest`, 실제 외부 연결 시험 제외·네트워크 차단) | **12파일 182개 통과**(신규 운영 설정 시험 6개 포함) |
| Worker 타입 검사(`tsc --noEmit`) | 통과 |
| Flutter 정적 분석 | No issues found |
| Flutter 시험(DEV/PROD Firebase 설정 분리 3개 포함) | 51개 통과 |
| 운영 Firebase 설정·UID 소속 | 이메일/비밀번호만 켜짐, UID는 prod에만 있음 |
| 운영 DB UID 판정(`mb_api`, READ ONLY) | 등록 UID만 ok, 변형 6종 거부 |
| 운영 DB 권한 ↔ API SQL(EXPLAIN) | 51/51 통과, 대조 4/4 거부 |
| 0008 목표 ↔ 운영 권한 | 불일치 0 |
| DEV 권한(카탈로그 읽기) | 0005 기본 권한 그대로, 차이 문서화(§4) |
| Git 비밀 파일 추적(임시 저장소 `check-ignore`) | 비밀·키 파일 모두 무시, 공개 설정은 추적 |
| 실제 UID 노출 검색(lib·test·workers·docs·db·packages·env·web) | 없음 |
| 결과 파일 비밀값 검사 | 모두 "비밀값 없음" |

실제 Production API 호출이나 배포는 하지 않았다.

## 9. API Worker 배포 전 남은 조건

1. **웹 호스팅 방식·주소 결정** → `ALLOWED_ORIGINS`, `env/app.prod.json`의 `API_BASE_URL`, Firebase 승인된 도메인, Web API 키 HTTP 리퍼러 제한.
2. **`wrangler.jsonc` 운영 설정 분리**: `FIREBASE_PROJECT_ID`=`my-buffett-prod`. dev 설정과 섞이지 않게 별도 설정 파일이나 env로 둔다.
3. **Cloudflare Secret 등록(승인 필요)**: `DATABASE_URL_API`(`mb_api` 주소), `ALLOWED_UIDS`(운영 UID). Node가 wrangler 표준 입력에 바이트를 직접 쓰는 방식으로 한다(PowerShell 파이프 BOM 금지, 12/4·이번 UID 사례).
4. **0008 결정**: 초안을 `db/migrations`로 옮김 → mb_db 시험 수정·임시 스키마 검증 → DEV 적용 → 운영 승인 적용(no-op).
5. **배포 후 첫 확인 계획**: `/health` → 앱 로그인 → `/auth/me`(UID 일치) → 포트폴리오 읽기. 쓰기는 사용자가 앱에서 직접 한다.
6. (수집 쪽, 이전 보고서) 12/8 14:00 KR 실행 성공과 12/4 보충, Cron CPU 10ms 초과 대응.

## 10. 이번 작업에서 변경한 것

- **운영 DB:** `mb_private.app_user`에 운영 UID 1행(active) 추가. 이 단계에서 승인된 유일한 데이터 변경이다. 권한·스키마·다른 데이터·`mb_ingest` 변경 없음.
- **로컬 파일**
  - `workers/test/app.test.ts`: 운영 설정 시험 6개 추가(가상 UID).
  - `.gitignore`: 키·인증서 패턴 추가.
  - `db/drafts/0008_mb_api_least_privilege.sql`: 신규 초안, 적용 안 함.
  - 이 문서와 `docs/phase7-3-plan.md` 7-3.6h 행.
- **하지 않은 것:** API Worker 배포, Cloudflare Secret 등록, `wrangler.jsonc` 변경, 운영 DB 권한 변경, 0008 적용(DEV·운영), DEV 허용 UID·개발 DB 변경, Firebase 설정 변경, 외부 시세 API 호출·수동 수집, 유료 전환.
