# Production Firebase 구성 및 `mb_api` 권한 설정 — 2026-12-07

대상: Firebase 프로젝트 `my-buffett-prod`(신규), Neon Production DB(호스트 지문 `f7e64bb4`)
이 문서에는 비밀번호·연결 문자열·API 키 값을 적지 않는다.

## 요약

| 구분 | 항목 | 상태 |
|---|---|---|
| 완료 | Firebase Production 프로젝트 `my-buffett-prod` 생성(Spark, 결제 계정 없음) | 완료 |
| 완료 | Production Web 앱 등록, Flutter 환경별 설정 분리(dev/prod) | 완료 |
| 완료 | `mb_api` LOGIN 활성화 + 비밀번호 저장(`env/db.prod.env`) + 최소 권한 정리 | 완료 |
| 완료 | 정적 분석·단위 시험·DEV/PROD 웹 빌드·권한 검증·Git 무시 규칙 점검 | 통과 |
| **미완료** | **Authentication 이메일/비밀번호 활성화** | **사용자 Console 작업 필요**(§2) |
| 미완료(범위 밖) | Production 사용자 계정·UID 등록, API Worker 배포, 호스팅 | 다음 단계 |

## 1. Firebase Production 프로젝트

- **사전 확인**
  - Firebase CLI(`.tools/firebase-cli`, v15.37.0)는 기존 계정으로 로그인돼 있었다. 계정 주소는 이 문서에 적지 않는다.
  - 프로젝트 목록에는 `my-buffett-dev`만 있었다.
  - 이 계정이 볼 수 있는 Google Cloud 프로젝트에도 `my-buffett-prod`는 없었다.
- **생성:** `firebase projects:create my-buffett-prod --display-name "My Buffett Prod"`
  - 결과: 프로젝트 ID `my-buffett-prod`, 상태 ACTIVE.
  - Google Analytics를 연결하지 않았다.
- **요금제:** Cloud Billing 조회 결과 `billingEnabled=false`, 결제 계정 없음 → **Spark(무료)**. 결제수단 요구는 없었다.
- **기본 Hosting 사이트:** Firebase가 프로젝트와 함께 기본 Hosting 사이트(`my-buffett-prod`)를 자동으로 만든다. 배포한 것은 없다.
- **DEV 프로젝트:** 변경 없음. DEV Auth 설정은 읽기만 했다(이메일/비밀번호 켜짐, 익명 꺼짐).

## 2. Authentication 이메일/비밀번호 — **미완료(사용자 작업 필요)**

- 조회 결과: Production 프로젝트의 Auth 설정이 `CONFIGURATION_NOT_FOUND`다. Authentication이 아직 초기화되지 않은 상태다(Identity Toolkit API는 켜져 있음).
- API로 초기화하는 길은 `identityPlatform:initializeAuth`뿐이다. 이 호출은 프로젝트를 **Identity Platform으로 업그레이드**하는 제품 변경이라 승인 범위 밖이다. 그래서 실행하지 않았다.
- 결론: 이메일/비밀번호 활성화는 **하지 못했다**. Console에서 해야 한다(§11).

## 3. Web 앱 등록과 Flutter 설정

- **Web 앱:** `My Buffett Prod Web`, App ID `1:1025168060096:web:dfb1823af43024b8a48725`.
  - authDomain `my-buffett-prod.firebaseapp.com`, storageBucket `my-buffett-prod.firebasestorage.app`.
- **공개값과 비밀값 구분**
  - 앱에 넣은 것: Firebase Web SDK 공개 설정(apiKey·appId·messagingSenderId·projectId·authDomain·storageBucket). 브라우저 번들에 그대로 들어가는 식별값이다.
  - 넣지 않은 것: 서비스 계정 키·Admin SDK 키·개인키. 만들거나 내려받지 않았다.
  - SDK 설정은 화면에 출력하지 않고 파일로 받아 스크립트로 채웠다.
- **변경한 파일**
  - `lib/firebase_options.dart`
    - `web`(dev, 기존 값 그대로)과 `prodWeb`(prod)을 두고, 빌드 값 `APP_ENV`로 고른다. `APP_ENV`는 `AppConfig`가 쓰는 값과 같다.
    - `dev`·`prod`가 아니면 설정을 고르지 않는다. 이때 앱은 "Firebase 설정 전" 화면을 보여 준다.
    - 상수 비교라서 컴파일러가 다른 환경 설정을 번들에서 뺀다.
    - 주의: `flutterfire configure`를 다시 실행하면 이 파일을 한 프로젝트 기준으로 덮어쓴다. 이 내용을 파일 머리 주석에 적었다.
  - `lib/auth/auth_gate.dart`: "Firebase 설정 전" 안내 문구에서 `my-buffett-dev`를 빼고 환경 중립 문구로 바꿨다.
  - `test/firebase_options_test.dart`(신규): 환경별 프로젝트 분리, 알 수 없는 환경 거부, 기본값 dev를 시험한다.
- **바꾸지 않은 것**
  - `env/app.prod.json`의 `API_BASE_URL`은 비워 두었다. Production API 주소가 확정되지 않았다.
  - `firebase.json`(flutterfire 매핑, dev)과 `workers/wrangler.jsonc`(`FIREBASE_PROJECT_ID`=dev)도 그대로다.

## 4. DEV와 Production 분리 상태

| 항목 | DEV | Production |
|---|---|---|
| Firebase 프로젝트 | `my-buffett-dev`(변경 없음) | `my-buffett-prod`(신규) |
| Flutter 빌드 | `--dart-define-from-file=env/app.dev.json` → `web` | `--dart-define-from-file=env/app.prod.json` → `prodWeb` |
| 빌드 결과 확인 | 번들에 dev 프로젝트만 있음 | 번들에 prod 프로젝트만 있음(dev 프로젝트 ID·발신자 번호 없음) |
| DB | Neon DEV(`d57e952c`), 이번에 접속 안 함 | Neon Production(`f7e64bb4`) |
| `mb_api` | 변경 없음(기존 마이그레이션 권한) | LOGIN + 최소 권한(§5) |

## 5. `mb_api` 권한 변경 전후

- **근거 조사**
  - API 소스(`workers/src/index.ts` → `resources.ts`·`planning.ts`·`holdings.ts`·`instruments.ts`)의 SQL을 표·작업별로 정리했다.
  - 트리거 함수(0001~0004)가 어떤 표를 건드리는지도 확인했다.
- **사용 중인 사용자 표:** account, asset, txn, price_daily, settings_history, target_allocation, risk_policy, monthly_plan, plan_item. txn_revision은 트리거가 삽입한다.
- **사용하지 않는 사용자 표 10개:** analysis_run, asset_opinion, benchmark, evidence, manual_valuation, monthly_summary, opinion_outcome, snapshot_daily, snapshot_position, watchlist.
  - 이 표들은 API 경로가 참조하지 않는다.
  - 이 표를 읽는 트리거는 이 표 자신의 트리거뿐이다. 사용 중인 표의 트리거는 monthly_plan·plan_item·asset만 읽고 txn_revision에만 쓴다.
  - 부모 삭제 때의 외래 키 연쇄 처리는 표 소유자 권한으로 실행된다. 그래서 회수해도 계정·자산 삭제에는 영향이 없다.
- **`ingest_log`:** 수집 코드(`ingest/`)와 PC 관리 스크립트만 쓴다. API는 쓰지 않는다.

### 역할 속성
| 항목 | 전 | 후 |
|---|---|---|
| LOGIN | false | **true** |
| SUPERUSER·CREATEROLE·CREATEDB·REPLICATION·BYPASSRLS·INHERIT | 모두 false | 모두 false(변경 없음) |
| 다른 역할의 구성원 | 없음 | 없음 |
| 소유 객체(표·스키마·함수) | 0 | 0 |
| statement_timeout | 15s | 15s |

### 표 권한(S=SELECT, I=INSERT, U=UPDATE, D=DELETE)
| 표 | 전 | 후 | 근거 |
|---|---|---|---|
| account | SIUD | SIUD | 생성·수정·삭제(`deleteAccount`) |
| asset | SIUD | SIUD | 생성·수정·삭제·종목 연결 |
| plan_item | SIUD | SIUD | 초안 항목 삭제(`deleteDraftItems`) |
| txn | SIU | SIU | 삭제 표시만(`deleted_at`) |
| price_daily | SIUD | **SIU** | upsert만, 삭제 경로 없음 |
| settings_history | SIUD | **SIU** | upsert만 |
| risk_policy | SIUD | **SIU** | upsert만 |
| monthly_plan | SIUD | **SIU** | 생성·상태 변경만 |
| target_allocation | SIUD | **SID** | 삭제 후 다시 넣음, UPDATE 경로 없음 |
| txn_revision | SI | **I** | 트리거가 삽입만 함, API가 읽지 않음 |
| 사용하지 않는 10개 표 | SIUD | **없음** | 참조하는 API 경로 없음 |
| data_source·fx_daily·instrument·instrument_price_daily | S | S | 시장·기준 정보 읽기만 |
| ingest_log·schema_migrations | 없음 | 없음 | 접근 금지 |
| mb_private.app_user·ctx_key | 없음 | 없음 | 비공개 스키마(USAGE 없음) |

그 밖(변경 없음):
- 스키마 `public`은 USAGE만 있고 CREATE는 없다. `mb_private`는 USAGE·CREATE 모두 없다. DB CREATE도 없다. CONNECT·TEMP는 PostgreSQL 기본값이다.
- 실행 함수: `mb_begin_request`·`mb_current_user`·`mb_revoke_sessions`(SECURITY DEFINER 3개).
- 시퀀스: `txn_revision_id_seq` USAGE.
- RLS: 사용자 표 20개 모두 RLS·FORCE RLS, 정책 4개씩. 변경 없음.
- PUBLIC에는 표 권한이 없고, 이번에 늘리지 않았다.

### 적용 방법
- 한 트랜잭션에서 실행했다(소유자 주소, 지문 `f7e64bb4` 확인 후).
  - `ALTER ROLE mb_api WITH LOGIN PASSWORD …`
  - `REVOKE` 4문장: 위 표의 굵은 항목.
- 첫 시도에서는 SCRAM 검증값(로컬 계산)을 보냈다. Neon이 "plaintext 비밀번호만 지원"으로 거부했고 트랜잭션 전체가 취소됐다.
  - 취소 뒤 스냅샷이 사전 스냅샷과 완전히 같음을 확인했다.
- 두 번째 시도는 기존 `mb_db:db roles` 명령과 같은 방식으로 했다. 비밀번호를 SQL 문자열로 TLS 연결 안에서 보냈다. 명령행 인수·화면·로그에는 남기지 않았다.
- `roles --env prod --confirm-prod`는 쓰지 않았다. 이 명령은 `MB_INGEST_PASSWORD`도 다시 적용해 `mb_ingest`를 건드리기 때문이다.

### 주의: DEV·마이그레이션과의 차이
- 이번 권한 정리는 **Production에만** 적용했다(DEV 유지 지시).
- 그래서 DEV(`mb_api` NOLOGIN, 0005 기본 권한)와 Production의 권한이 다르다. `schema_report` 비교에도 이 차이가 나온다.
- 마이그레이션 0005·0007을 새 DB에 다시 적용하면 기존 넓은 권한이 생긴다.
- 권장: 같은 내용을 마이그레이션 0008(권한만, 스키마 변경 없음)로 만들어 DEV에도 적용한다(별도 승인).
- 되돌리기: 회수한 권한을 같은 표에 `GRANT`로 다시 주면 된다. 회수 목록은 위 표에 있다.

## 6. 테이블별 최종 권한(Production `mb_api`)

```
account:SIUD  asset:SIUD  plan_item:SIUD  txn:SIU
price_daily:SIU  settings_history:SIU  risk_policy:SIU  monthly_plan:SIU
target_allocation:SID  txn_revision:I
data_source:S  fx_daily:S  instrument:S  instrument_price_daily:S
그 밖의 표(ingest_log, schema_migrations, 사용하지 않는 10개, mb_private.*): 없음
```
`mb_api`로 직접 접속해 `has_table_privilege`로 확인한 값이다. TRUNCATE·REFERENCES·TRIGGER는 어느 표에도 없다.

## 7. 비밀번호 저장

- 프로젝트 도구 `workers/scripts/mb-api-password.mjs create --env-file env/db.prod.env`로 만들었다(256비트, base64url 43자, 값 비표시).
- 저장 위치: `env/db.prod.env`의 `MB_API_PASSWORD` 한 줄(.gitignore `*.env` 대상).
- 다른 항목은 변경되지 않았다. 해당 줄을 뺀 파일 내용의 해시가 전후 같다. `DATABASE_URL_PROD`·`MB_INGEST_PASSWORD`는 출력하거나 덮어쓰지 않았다.
- 점검(값 없이 참/거짓만): 기존 `mb_ingest`·소유자 비밀번호와 다르다.
- 이 문서·터미널 출력·스크립트 결과 파일에는 값이 없다. 결과 파일은 비밀값 검사를 통과했다.

## 8. Production DB 지문

모든 접속에서 호스트 지문이 `f7e64bb4`였다: 사전 스냅샷, 적용, 롤백 확인, 사후 스냅샷, `mb_api` 접속 확인. DEV(`d57e952c`)에는 접속하지 않았다.

## 9. 데이터 변경 여부

- **데이터 변경 없음.** 사전·사후 스냅샷의 행 수가 모든 표에서 같다.
  - 공용 표: instrument 6, instrument_price_daily 1,402, fx_daily 771, data_source 7, ingest_log 12, schema_migrations 7.
  - 사용자 표 20개: 0.
  - `mb_private`: app_user 0, ctx_key 1.
- **스키마·RLS·정책 변경 없음.** 표·열·색인·함수·정책 수가 그대로다.
- **`mb_ingest`:** 속성·권한(공용 표 5개 SIU, `ingest_log_id_seq` USAGE) 모두 변경 없음.
- **수집 Worker:** 변경·재배포·수동 실행 없음. Secret도 그대로다.
- 쓰기 시험은 하지 않았다. 확인은 모두 READ ONLY 트랜잭션과 카탈로그 조회로 했다.

## 10. 시험 결과

| 시험 | 결과 |
|---|---|
| `flutter analyze` | No issues found |
| `flutter test` | 51개 모두 통과(신규 `firebase_options_test.dart` 3개 포함) |
| DEV 웹 빌드(`env/app.dev.json`, 임시 폴더 출력) | 성공. 번들에 `my-buffett-dev`만 있음 |
| PROD 웹 빌드(`env/app.prod.json`, 임시 폴더 출력) | 성공. 번들에 `my-buffett-prod`만 있음(dev 흔적 없음), 개인키·서비스 계정 흔적 없음 |
| 기존 `build/web` | 건드리지 않음 |
| `mb_api` 접속(READ ONLY) | `current_user`=`mb_api`, LOGIN true, 과도한 속성 없음 |
| `mb_api` 공용 시세 읽기 | instrument 6 · 가격 1,402 · 환율 771 |
| `mb_api` 사용자 표 읽기(요청 컨텍스트 없음) | 0행(RLS) |
| `mb_api` 접근 거부 | ingest_log·schema_migrations·watchlist·txn_revision 읽기·mb_private.app_user 모두 42501 |
| 스키마·DB CREATE | 없음 |
| Git 무시 규칙(저장소가 없어 임시 저장소에서 같은 .gitignore로 시험) | `env/db.*.env`·`workers/.dev.vars`·`.env`·`db/applied`·`db/backups`·`.tools` 무시됨. `env/app.*.json`·`lib/firebase_options.dart`는 공개값이라 추적 대상(의도대로) |
| 키 파일 검색 | 서비스 계정 JSON·adminsdk·`.pem`·`.p12`·`.key`·`google-services.json` 없음. 앱·웹 폴더에 개인키 흔적 없음 |

보안 참고:
- 현재 .gitignore에는 서비스 계정 JSON(`*-adminsdk-*.json`)·`*.pem` 패턴이 없다. 해당 파일은 없지만 예방용으로 추가를 권장한다(이번에는 변경하지 않음).
- 이 폴더는 아직 Git 저장소가 아니다.

## 11. 사용자가 Firebase Console에서 직접 할 작업

1. Firebase Console → 프로젝트 **My Buffett Prod**(`my-buffett-prod`) → Authentication → **시작하기(Get started)**.
2. Sign-in method → **이메일/비밀번호** → 첫 번째 스위치(이메일/비밀번호)만 사용 설정 → 저장.
   - "이메일 링크(비밀번호가 없는 로그인)"는 켜지 않는다. 익명·전화·Google 등 다른 제공업체도 켜지 않는다.
   - 화면에 Identity Platform 업그레이드나 결제 연결 안내가 나오면 진행하지 말고 알려 준다.
3. (권장) Google Cloud Console → `my-buffett-prod` → API 및 서비스 → 사용자 인증 정보 → Web API 키에 **HTTP 리퍼러 제한**을 건다. 운영 웹 주소가 정해진 뒤에 한다.
4. (다음 단계) 운영 웹 호스팅 주소가 정해지면 Authentication → 설정 → **승인된 도메인**에 추가한다. 기본값은 localhost·`my-buffett-prod.firebaseapp.com`·`my-buffett-prod.web.app`이다.
5. (다음 단계) 운영에서 쓸 본인 계정을 Console 사용자 탭이나 앱에서 직접 만든다. 이번에는 사용자를 만들지 않았다. UID 등록은 아래 §12 2번이다.

## 12. API Worker(`my-buffett-api`) 배포를 시작하기 위한 남은 조건

1. §11의 1~2번(이메일/비밀번호 활성화) 완료.
2. Production 사용자: 본인 계정 생성 → UID 확인 → `dart run mb_db:db users add - --env prod --confirm-prod`(표준 입력, `--dry-run` 먼저). 별도 승인이 필요하다.
3. API Worker 운영 설정. 현재 `workers/wrangler.jsonc`는 DEV 기준이다(`FIREBASE_PROJECT_ID`=`my-buffett-dev`).
   - `FIREBASE_PROJECT_ID`=`my-buffett-prod`
   - `ALLOWED_ORIGINS`(운영 웹 주소)
   - Secret `DATABASE_URL_API`(`mb_api` 주소, 소유자 주소 금지)
   - `ALLOWED_UIDS`
   - Secret은 Node로 표준 입력에 직접 써서 등록한다. PowerShell 파이프는 BOM 문제가 있다(12/4 사례).
4. 운영 웹 호스팅 방식·주소 결정. 이 주소에 따라 `env/app.prod.json`의 `API_BASE_URL`, Firebase 승인된 도메인, CORS가 정해진다.
5. 마이그레이션 0008(이번 권한 정리를 코드로 고정, DEV 반영) 여부 결정.
6. 수집 쪽 확인(이전 보고서): 12/8 14:00 KR 실행 성공과 12/4 보충, Cron CPU 10ms 초과 대응.

## 13. 이번 작업에서 실제로 변경한 것

- **Firebase:** 프로젝트 `my-buffett-prod` 생성(Spark), Web 앱 1개 등록. Auth·사용자·Hosting 배포·결제 변경 없음.
- **Neon Production:** `mb_api` LOGIN + 비밀번호, `mb_api` 표 권한 회수(§5). 데이터·스키마·`mb_ingest` 변경 없음.
- **로컬 파일**
  - `env/db.prod.env`: `MB_API_PASSWORD` 줄 추가.
  - `lib/firebase_options.dart`, `lib/auth/auth_gate.dart`: 수정.
  - `test/firebase_options_test.dart`: 신규.
  - 이 문서와 `docs/phase7-3-plan.md`의 7-3.6h 행 상태.
- **하지 않은 것:** `my-buffett-api` 배포, `my-buffett-ingest` 수정·재배포, Cron 실행, 외부 시세 API 호출, Cloudflare Secret 등록, Firebase DEV 변경, DEV DB 접속, Git 저장소 생성·Push, 웹 호스팅 배포, 서비스 계정 키 생성.
