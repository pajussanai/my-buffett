# Phase 7-3.6e 운영 DB 사전 점검과 마이그레이션 계획

점검일: 2026-12-02 · 범위: 운영(Production) DB 읽기 전용 조회. 마이그레이션·역할·데이터 변경 없음.
연결 문자열, 비밀번호, 호스트(엔드포인트) 등 민감한 값은 이 문서에 적지 않는다.

## 1. 접속 결과
| 항목 | 결과 |
|---|---|
| 연결정보 | `env/db.prod.env` 의 `DATABASE_URL_PROD`(기존 `mb_db` `loadDatabaseUrl`·`openDatabase`). 다른 주소로 대체하지 않았고, 값을 복사하거나 출력하지 않았다 |
| 점검 도구 | `packages/mb_db/tool/prod_preflight.dart`(이번에 추가, 읽기 전용). 세션 `default_transaction_read_only = on` + `SET TRANSACTION READ ONLY` 안에서만 조회했다(확인값 `transaction_read_only=on`) |
| 쓰지 않은 명령 | `db status`, `db migrate --env prod`(미리보기 포함). 둘 다 시작할 때 `create table if not exists schema_migrations`를 실행해 운영에 표를 만든다(§7 위험 2) |
| 접속 | 성공(약 2.2초, 쉬던 컴퓨트가 깨어나는 시간 포함) |
| 대상 확인 | 개발 DB와 호스트가 다르다. 지역은 개발과 같다(ap-southeast-1). 풀러가 아닌 직접 연결 주소다 |
| 출력 검사 | 점검 출력에 비밀번호·호스트·엔드포인트 id·`postgres://` 형식 없음(검사 후 읽음) |

## 2. DB 기본 정보
| 항목 | 값 |
|---|---|
| PostgreSQL | 18.7(`server_version_num` 180007), aarch64 Linux |
| 데이터베이스 | `neondb`(목록: `neondb`, `postgres`) · 소유자 `neondb_owner` · 크기 약 7.4MiB(빈 DB 기본 크기) |
| 접속 계정 | `neondb_owner`(current_user = session_user) |
| 인코딩·정렬·시간대 | UTF8 · C.UTF-8 · GMT |
| 지역 | ap-southeast-1(호스트 이름 기준) |
| SSL | 연결 문자열 `sslmode=require` → 드라이버가 TLS를 강제한다(암호화 필수, 인증서 검증은 하지 않음). `pg_stat_ssl.ssl = false` 는 Neon 프록시 뒤 서버 쪽 구간 값으로 보인다. 클라이언트 구간 값이 아니다(추정) |
| 상태 | 신규 빈 DB(아래 §3) |

## 3. 스키마·표 상태
| 항목 | 결과 |
|---|---|
| 스키마 | `public`(소유 `pg_database_owner`)만 있음. `mb_private` 없음 |
| 사용자 객체 | 표·색인·시퀀스·뷰 0 · 함수 0 · RLS 정책 0 · 트리거 0 |
| 데이터 | 표 0개, 행 0 |
| 확장 | `plpgsql`만 설치. `pgcrypto`(0005 필요)는 사용 가능(1.4), 미설치 |
| 마이그레이션 기록 | DB에 `schema_migrations` 없음. 로컬 `db/applied/`에 `prod.jsonl` 없음(`dev.jsonl`만). 둘이 일치한다: 운영에는 아무것도 적용되지 않았다 |
| DB·역할 설정 | `pg_db_role_setting` 없음(0003의 유휴 트랜잭션 60초 설정 전) |

## 4. 역할·권한 상태
| 역할 | LOGIN | 속성 | 비고 |
|---|---|---|---|
| `neondb_owner`(접속 계정) | 예 | SUPERUSER 아님, CREATEROLE·CREATEDB·REPLICATION·BYPASSRLS 예, `neon_superuser` 구성원 | DB 소유자. DB CREATE·public CREATE·USAGE 권한 있음 → 0001~0007 실행 가능 |
| `neon_superuser`·`neon_service`·`cloud_admin`·`token_roles` | — | Neon 관리 역할 | 손대지 않는다 |
| `mb_api` | — | **없음** | 0005가 NOLOGIN으로 만든다 |
| `mb_ingest` | — | **없음** | 0005가 NOLOGIN으로 만든다 |

- `mb_api`·`mb_ingest`·PUBLIC의 표 권한은 없다(표 자체가 없음).
- 권한 분리는 마이그레이션 뒤에 생긴다.
  - 소유자는 PC 도구 전용이다(BYPASSRLS가 있어 Worker에 넣지 않는다).
  - `mb_api`는 RLS 아래 사용자 표를 쓰고, `mb_ingest`는 공용 표만 쓰며 DELETE가 없다.
- 역할 비밀번호(해시)는 조회하지 않았다.

## 5. 마이그레이션 0001~0007 적용 계획
운영 DB가 실제로 비어 있으므로(§3) 기존 데이터에 대한 영향은 없다. 모든 파일이 대기 상태다.

| 버전 | SHA-256(앞 12) | 만드는 것·바꾸는 것 | 사전 조건(운영 확인) | 실패 시 |
|---|---|---|---|---|
| 0001_core | 00978d1c2c72 | 기본 표 10개(account, asset, txn, txn_revision, price_daily, fx_daily, data_source, ingest_log, manual_valuation, settings_history), 색인, 갱신 시각·거래 이력 트리거 | `public` CREATE 권한 — 있음 | 파일 단위 트랜잭션이라 통째로 되돌려진다 |
| 0002_planning | 29ab40e17c0d | 계획·분석 표 13개, 예산·승인 잠금 트리거, 활성 계획 1개 고유 색인 | 0001 | 통째로 되돌림 |
| 0003_integrity_fixes | 5c43e76f6ee4 | 외래키를 (id, user_id) 복합키로 교체, 예산 검사 트리거, **DB 기본값 `idle_in_transaction_session_timeout = 60s`**(`ALTER DATABASE`) | DB 소유자 — 맞음 | 통째로 되돌림(ALTER DATABASE SET도 트랜잭션 안에서 실행됨) |
| 0004_ownership | c4ace516deb3 | 소유권 정리(자식 표 user_id, 소유자 채움 트리거, 색인). 고아 데이터가 있으면 중단하는 점검 포함 | 데이터 없음 → 점검 통과 예상 | 통째로 되돌림 |
| 0005_auth_rls | 0d6914f6a693 | `pgcrypto` 확장, 역할 `mb_api`·`mb_ingest`(NOLOGIN, NOBYPASSRLS, NOINHERIT, statement_timeout 15s/120s), 비공개 스키마 `mb_private`(app_user, ctx_key + 난수 1행), 요청 컨텍스트 함수(SECURITY DEFINER), 사용자 표 20개 RLS·FORCE RLS·정책 4개씩, PUBLIC 권한 회수 | CREATEROLE — 있음 · `pgcrypto` 사용 가능 — 있음 · 역할 없음 → 새로 만듦 · current_schema = public — 맞음 | 통째로 되돌림. 역할 생성도 트랜잭션 안이라 함께 취소된다 |
| 0006_manual_price_source | 1ff9e2aaf675 | `data_source`에 `manual` 1행 | 0001 | 통째로 되돌림 |
| 0007_public_instruments | 56e0ff54a87f | 공용 표 `instrument`·`instrument_price_daily`, `asset.instrument_id`, 실행 중복 방지 고유 색인, 출처 6행, 권한(mb_api 읽기, mb_ingest 읽기·쓰기) | 0005의 역할 | 통째로 되돌림 |

- **실행 순서:** 0001 → 0007을 번호 순서로 실행한다. 각 파일은 한 트랜잭션이고, 성공하면 `schema_migrations`에 기록한다. 중간 파일이 실패하면 그 파일만 되돌려지고 앞 파일들은 남는다. 고친 뒤 다시 실행하면 남은 것부터 적용한다.
- **DEV와 차이:** 없음.
  - `db/applied/dev.jsonl` 기록: 0001~0003(11-26), 0004~0005(11-27), 0006(12-01), 0007(12-01).
  - 기록된 체크섬이 지금 파일과 모두 같다.
  - DEV는 단계별로 적용했고(사이에 데이터가 있었음), 운영은 빈 DB에 한 번에 적용한다.
- **승인 장치(`mb_db` `prod_gate.dart`):**
  - `migrate --env prod`는 승인 코드가 있어야 적용한다. 승인 코드는 대기 목록의 버전과 체크섬으로 만든 SHA-256 앞 12자리다.
  - `--backup`도 필요하다: 파일 경로, `snapshot:<이름>`, `none:<이유>` 중 하나.
  - 파일이 바뀌어 대기 목록이 달라지면 적용하지 않는다.
  - 적용·거부는 `db/applied/prod.jsonl`에 남는다(비밀번호 제외, git 제외).
  - 지금 파일 기준 승인 코드(0001~0007 전체 대기)는 `7fad9e6fdaa0`이다(같은 계산식으로 로컬 계산). 적용 단계의 미리보기 화면에서 다시 확인한다.
- **적용 뒤 기대 상태**(같은 점검 도구로 다시 확인):
  - 스키마 `public`, `mb_private`.
  - 역할 `mb_api`·`mb_ingest` 모두 NOLOGIN.
  - `pgcrypto` 설치.
  - `data_source` 7행, 나머지 표 0행.
  - `idle_in_transaction_session_timeout=60s`, 역할별 statement_timeout.
  - `schema_migrations` 7행.

## 6. 백업과 복구
| 항목 | 결과 |
|---|---|
| `pg_dump`·`psql`·`pg_restore` | **이 PC에 없음**(PATH, Program Files, scoop 확인). 임의로 설치하지 않았다 |
| 버전 호환 | 서버가 PostgreSQL 18.7이다. 쓰려면 18 이상 클라이언트가 필요하다 |
| 지금 백업할 데이터 | 없음(표 0, 행 0) |

**이번 적용(빈 DB)의 백업 방법:** 데이터가 없으므로 되돌리기는 "빈 상태로 돌아가기"다.

| 방법 | 내용 | 비고 |
|---|---|---|
| `--backup none:<이유>`(권장) | 예: `none:빈 DB(표 0·행 0, 7-3.6e 사전 점검 2026-12-02)` | 승인 장치가 받는 형식. 점검 결과가 근거 |
| Neon 수동 스냅샷(선택) | 콘솔에서 적용 전 스냅샷 1개(Free 1개) → `--backup snapshot:<이름>` | 사용자가 콘솔에서 만든다. 만들기 전에 Billing 화면 표시를 확인한다(`docs/billing-safety.md`) |
| 시점 복원 | Free 복원 기록 6시간 | 적용 직후 문제를 찾았을 때만 |
| 최후 수단 | 운영 프로젝트를 지우고 다시 만든다 | 데이터가 없을 때만 가능 |

- **복구(빈 DB로 되돌리기):** 스냅샷이나 시점 복원으로 적용 전 시각으로 되돌린다. 또는 0001~0007의 역순으로 객체를 지운다.
  - 객체를 지울 때는 역할(`mb_api`·`mb_ingest`)이 클러스터 전역이라 따로 지워야 한다.
  - 역순 삭제는 실수 위험이 있어 권장하지 않는다. 스냅샷·시점 복원을 먼저 쓴다.

**데이터가 생긴 뒤**(종목 등록·백필·앱 사용 뒤) 정기 백업 방법은 둘 중 하나를 고른다(승인 필요).

1. **PostgreSQL 18 클라이언트 설치**(사용자 승인 후):
   - 백업 명령(제안, 이번에는 실행하지 않음):
     ```powershell
     # 연결 문자열은 환경변수로만(명령행에 쓰지 않음). 파일은 db/backups(git 제외)에 둔다
     pg_dump --format=custom --no-owner --file db\backups\prod-YYYYMMDD.dump "$env:DATABASE_URL_PROD"
     pg_restore --list db\backups\prod-YYYYMMDD.dump   # 목록이 읽히면 파일 정상
     ```
   - 필요한 권한: 소유자(`neondb_owner`). 표 읽기와 `mb_private` 읽기가 필요하다.
   - 복구는 새 Neon 브랜치나 프로젝트에 `pg_restore --no-owner --dbname ...`로 한다.
   - 역할(`mb_api`·`mb_ingest`)은 덤프에 들어가지 않는다. 대상에 0005로 먼저 만든다.
   - 덤프 파일에는 실제 자산 데이터가 들어 있다. `db/backups/`(git 제외)에 두고 공유 폴더·클라우드 동기화에는 두지 않는다.
2. **논리 내보내기 스크립트:** DEV 7-3.3·7-3.5에서 쓴 방식이다(소유자 READ ONLY 한 트랜잭션으로 표 데이터·구조를 JSON으로 저장). 설치가 필요 없다.
   - 검증은 표별 행 수와 해시 비교로 한다.
   - 복구는 JSON을 다시 넣는 스크립트가 따로 필요하다. 덤프보다 복구가 번거롭다.

## 7. 위험과 대응
| # | 위험 | 대응 |
|---|---|---|
| 1 | 백업 도구가 없다 | 이번 적용은 빈 DB라 `none:<이유>`(+ 선택 스냅샷)로 충분하다. 데이터가 생기기 전에 §6 1·2 중 하나를 정한다 |
| 2 | `db status`·`db migrate --env prod`(미리보기)가 운영에 `schema_migrations` 표를 먼저 만든다(`Migrator._ensureTable`) | 그 표는 적용 때 어차피 생기고 데이터 영향도 없다. 다만 "미리보기 = 읽기 전용"이 아니다. 둘 중 하나: (a) 적용 승인과 함께 미리보기 실행을 허용, (b) 적용 전에 `status`가 표가 없으면 만들지 않고 "전부 대기"로 답하도록 고친다(코드 변경 승인) |
| 3 | 중간 파일 실패 | 파일 단위로 되돌려지고 앞 파일은 남는다. 원인을 고친 뒤 같은 절차(새 승인 코드)로 이어서 적용한다. 빈 DB라 데이터 손상은 없다 |
| 4 | 승인 코드 불일치 | 파일이 바뀌면 코드가 달라져 적용이 거부된다(의도된 보호). 미리보기에서 다시 확인한다 |
| 5 | `sslmode=require`는 암호화만 하고 서버 인증서를 검증하지 않는다 | 사용자가 `env/db.prod.env`의 `sslmode=require`를 `sslmode=verify-full`로 바꾸면 `mb_db`가 인증서까지 검증한다. 바꾼 뒤 접속 확인이 필요하다(선택) |
| 6 | 소유자 계정은 BYPASSRLS·CREATEROLE이다 | PC의 `env/db.prod.env`에만 둔다. Worker·스크립트 인자·채팅에 넣지 않는다. 수집 Worker는 `mb_ingest`만 쓴다 |
| 7 | 0003의 `ALTER DATABASE ... idle_in_transaction_session_timeout = 60s` | 모든 새 연결에 적용된다(의도: 무료 CU-시간 보호). 60초 넘게 트랜잭션을 연 채 두는 작업이 없는지 이미 DEV에서 확인했다 |
| 8 | 0005 역할은 클러스터 전역이다 | 운영 프로젝트에는 없으므로 새로 NOLOGIN으로 만든다. LOGIN과 비밀번호는 별도 단계(`roles --env prod --confirm-prod`, 승인 필요) |
| 9 | 복원 기록은 6시간뿐이다 | 적용 직후 같은 점검 도구로 바로 확인한다 |
| 10 | Free 사용량 | 적용은 수 초 걸린다. 쉬던 컴퓨트가 깨어나 5분 뒤 다시 쉰다. 사용량 영향은 작다 |

## 8. 실행 전 사용자 승인 항목
1. **미리보기 방식:** §7-2의 (a) 미리보기가 `schema_migrations`를 만드는 것을 허용하거나, (b) `status`를 읽기 전용으로 고치는 코드 변경을 먼저 승인한다.
2. **백업 방식:** `none:빈 DB(표 0·행 0, 사전 점검 2026-12-02)` 또는 사용자가 콘솔에서 만든 스냅샷 `snapshot:<이름>`.
3. **0001~0007 운영 적용:** 승인 코드 `7fad9e6fdaa0`(미리보기에서 같은지 확인).
4. (선택) `sslmode=verify-full`로 바꾸기. 사용자가 파일을 직접 고친다.
5. (다음 단계, 별도 승인) `mb_ingest` 운영 LOGIN과 비밀번호. `mb_api`는 NOLOGIN을 유지한다.

## 9. 다음 단계 순서
1. 위 1·2·3 승인 → 미리보기(대기 목록·체크섬·위험 문장·승인 코드 확인) → `migrate --env prod --approve <코드> --backup <...>`.
2. 같은 읽기 전용 점검 도구로 적용 결과를 확인한다(§5 기대 상태). `db/applied/prod.jsonl`을 확인한다.
3. `mb_ingest` LOGIN(승인 후): `MB_INGEST_PASSWORD`를 안전하게 만들어 `env/db.prod.env`에만 둔다(출력 없음) → `roles --env prod --confirm-prod` → 권한 확인.
4. 운영 종목 등록 → 초기 백필(PC 스크립트, 목록·호출 수 승인).
5. 수집 Worker 배포(Cron 함께) → Secret 등록 → 첫 Cron 결과·CPU 확인.
6. (별도 단계) Firebase 운영 프로젝트와 사용자 API Worker.

## 10. 적용 전 재검증(2026-12-02, 읽기 전용)
- **코드 보완:** `Migrator.status`가 추적 표(`schema_migrations`)를 만들지 않도록 고쳤다.
  - 표가 없으면 적용 0건으로 보고, READ ONLY 트랜잭션에서 조회한다. 표는 실제 적용(`migrate`)에서만 만든다.
  - `db` 명령의 첫 줄은 호스트 대신 계정·DB·지역·호스트 지문을 보여 준다. 운영이면 `*** PRODUCTION(운영) ***`로 표시한다.
  - 마이그레이션 파일과 체크섬은 바꾸지 않았다.
- **실제 확인 순서:**
  1. 개발 `db status`: 0001~0007 모두 적용.
  2. 운영 점검.
  3. 운영 `db status`: 7개 모두 대기.
  4. 운영 `migrate` 미리보기(승인 없음 → 거부, 로컬 `db/applied/prod.jsonl`에 refused 기록).
  5. 운영 점검 다시.
- **결과:** 미리보기 뒤에도 운영에 `schema_migrations`가 없다. 점검 두 번의 결과가 시각을 빼고 같다. 표 0, 행 0, 역할 `mb_api`·`mb_ingest` 없음, PostgreSQL 18.7, ap-southeast-1, 개발과 다른 호스트로 §1~§4와 같다.
- **승인 코드:** 도구 미리보기가 다시 계산한 값이 `7fad9e6fdaa0`이다. 로컬 계산과 같다.
- **미리보기의 위험 문장 표시:**
  - 0004의 `update`·`alter column` 6쌍은 빈 표라 0행이 바뀐다.
  - 0005의 `update app_user` 2개는 함수 본문(`mb_revoke_sessions`·`rotate_uid`) 안의 문장이다. 적용할 때 실행되지 않는다.
- **스냅샷:** 이 PC에는 Neon CLI가 없고, 콘솔은 사용자만 접근한다. 그래서 스냅샷 유무는 확인하지 못했다. 사용자가 스냅샷을 만들지 않으면 §6의 `none:` 백업을 쓰고, 적용 직전에 표 0·행 0을 다시 확인한다.

## 11. 운영 적용 결과(2026-12-02 08:59 UTC)
- **백업:** 사용자가 Neon 콘솔에서 만든 수동 스냅샷 `production at 2026-12-02 08:56:59 UTC (manual)`. 옵션은 `--backup "snapshot:production at 2026-12-02 08:56:59 UTC (manual)"`이다.
  - 승인 장치는 `snapshot:` 접두어와 이름이 있는지만 검사한다. 스냅샷이 실제로 있는지는 확인하지 않는다(이름 기록만).
- **적용 직전 확인:**
  - 운영 호스트 지문 `f7e64bb4`, 개발 `d57e952c`(서로 다름).
  - 표 0, 행 0, `schema_migrations` 없음, 역할 없음, 7개 대기.
- **적용:** `dart run mb_db:db migrate --env prod --approve 7fad9e6fdaa0 --backup "snapshot:..."`

  | 버전 | 결과 | 걸린 시간 |
  |---|---|---|
  | 0001 core | 성공 | 410ms |
  | 0002 planning | 성공 | 501ms |
  | 0003 integrity_fixes | 성공 | 381ms |
  | 0004 ownership | 성공 | 382ms |
  | 0005 auth_rls | 성공 | 427ms |
  | 0006 manual_price_source | 성공 | 367ms |
  | 0007 public_instruments | 성공 | 368ms |

  기록: `db/applied/prod.jsonl`(ok, 승인 코드·백업 이름·체크섬).
- **적용 뒤 상태(읽기 전용 확인):**

  | 항목 | 결과 |
  |---|---|
  | `db status --env prod` | 0001~0007 모두 적용 |
  | `schema_migrations` | 7행, 체크섬이 파일과 같음 |
  | 스키마 | `public`, `mb_private` |
  | 객체 수 | 표 28, 색인 60, 시퀀스 2, 함수 48, 트리거 13, RLS 정책 80 |
  | 데이터 | `data_source` 7행(manual + 0007의 출처 6), `schema_migrations` 7행, `mb_private.ctx_key` 1행(0005가 만드는 무작위 서명 키), 나머지 25개 표 0행 |
  | 확장·설정 | `pgcrypto` 1.4. DB 기본값 `idle_in_transaction_session_timeout=60s`. `mb_api` statement_timeout 15s, `mb_ingest` 120s |
  | RLS | 사용자 표 20개 모두 ENABLE·FORCE, 표마다 `mb_api` 정책 4개(80개) |
  | RLS 없는 표 8개 | 공용·시스템 표(`data_source`, `fx_daily`, `ingest_log`, `instrument`, `instrument_price_daily`, `schema_migrations`, `mb_private.app_user`·`ctx_key`). 권한으로 보호하며 개발과 같다 |
  | PUBLIC 권한 | 표 권한 없음. `mb_private` 사용 불가. `public` 스키마는 USAGE만 있고 CREATE는 없다 |
  | PUBLIC 함수 실행 | 트리거 함수 6개에만 있다(PostgreSQL 기본값, 트리거로만 실행되며 직접 호출 불가, 개발과 같음). 요청 컨텍스트 함수는 `mb_api`만 실행한다 |
  | `mb_api` | NOLOGIN. 사용자 표 20개 + 공용 4개 읽기(SELECT 24). `ingest_log`·`schema_migrations` 권한 없음. `mb_private` 사용 불가. 실행 함수는 `mb_begin_request`·`mb_current_user`·`mb_revoke_sessions` |
  | `mb_ingest` | NOLOGIN. `data_source`·`fx_daily`·`ingest_log`·`instrument`·`instrument_price_daily`에 SELECT·INSERT·UPDATE만 있다(DELETE 없음). 사용자 표·`mb_private` 권한 없음 |
  | 역할 속성 | 둘 다 SUPERUSER·CREATEROLE·CREATEDB·REPLICATION·BYPASSRLS·INHERIT 아님, 만료일 없음 |
  | 역할 구성원 | `mb_api ← neondb_owner`, `mb_ingest ← neondb_owner`. PostgreSQL 16 이상에서 CREATEROLE 역할이 역할을 만들면 만든 쪽이 자동으로 관리 구성원이 된다. 개발과 같다. `mb_*`가 다른 역할의 구성원인 경우는 없다 |
  | 비밀번호 | 직접 조회는 불가하다(`pg_authid`는 superuser 전용). 0005가 PASSWORD 없이 NOLOGIN으로 만들었고 `roles` 명령은 실행하지 않았으므로 비밀번호는 NULL이다 |
- **개발과 비교(`packages/mb_db/tool/schema_report.dart`, 두 DB 모두 READ ONLY):**
  - 비교 대상은 `public`·`mb_private` 전체다: 스키마, 열, 제약, 색인, 함수(본문 해시·SECURITY DEFINER·search_path), 트리거, RLS, 정책, 표·함수·시퀀스·스키마 권한, 역할 속성·구성원, 확장, DB·역할 설정, 적용 기록(버전·체크섬).
  - 946줄씩, **차이 0줄**. 데이터 행 수는 비교에서 뺐다.
- **하지 않은 것:**
  - `mb_api`·`mb_ingest` LOGIN, 역할 비밀번호.
  - 종목 등록·백필·실제 외부 API 호출.
  - Cloudflare 로그인·Secret·배포·Cron, Firebase 운영.
  - 유료 전환, 데이터 삭제·초기화.
  - 개발 DB는 읽기만 했다(`db status`, 스키마 목록).

## 12. 운영 `mb_ingest` LOGIN(2026-12-03, 7-3.7a)
- **비밀번호:** 사용자가 로컬에서 만들어 `env/db.prod.env`의 `MB_INGEST_PASSWORD`에 넣었다(git 제외, 값은 어디에도 출력·기록하지 않음).
  - 점검 결과: 24자 이상, 문자 종류 4가지, 운영·개발 소유자 비밀번호와 다름.
  - `MB_API_PASSWORD`는 파일과 환경변수 어디에도 없다.
- **실행:** `dart run mb_db:db roles --env prod --confirm-prod`(실행 전 호스트 지문 `f7e64bb4` 확인).
  - `mb_api`: `MB_API_PASSWORD` 없음 → 건너뜀(NOLOGIN 유지).
  - `mb_ingest`: LOGIN 설정 완료.
- **접속 검증(`packages/mb_db/tool/ingest_login_check.dart`, `mb_ingest`로 READ ONLY):** 전부 통과.
  - 운영 호스트에 접속 성공. `current_user`·`session_user`가 모두 `mb_ingest`이고, `SELECT 1`이 된다.
  - 공유 표 5개는 SELECT·INSERT·UPDATE만 있고 DELETE·TRUNCATE가 없다(표 권한 15개). `instrument` 실제 읽기도 된다.
  - 사용자 표(account·asset·txn·price_daily·settings_history)는 권한이 없고 실제 조회도 42501로 거부된다.
  - `mb_private`는 USAGE·CREATE가 없고, `app_user`·`ctx_key` 조회가 42501로 거부된다. `public` CREATE도 없다.
  - 요청 컨텍스트 함수(`mb_begin_request`) 실행이 42501로 거부된다.
  - 역할 속성: SUPERUSER·BYPASSRLS·CREATEROLE·CREATEDB·INHERIT 아님.
  - 접속 주소는 소유자 주소의 호스트·DB에 `mb_ingest`와 비밀번호를 붙여 메모리에서만 만들었다.
- **개발과 비교(`schema_report.dart`):** 구조 차이는 `role mb_ingest`의 LOGIN 한 줄뿐이다(운영 true, 개발 false). 권한·RLS·정책은 같다. 운영 데이터 행 수는 그대로다(합계 15).
- **변경하지 않은 것:** `mb_api`(NOLOGIN), 다른 역할, 표·권한·RLS, 마이그레이션, 개발 DB(읽기만), 종목·백필·외부 API·Cloudflare.
- **PC 관리 스크립트(§18 설계 문서):** `DATABASE_URL_INGEST_PROD`를 PowerShell 창의 환경변수로만 읽는다. 파일에는 두지 않는다. 다음 단계(종목 등록·백필)에서 그 창에서만 설정한다.
