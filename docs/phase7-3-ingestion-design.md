# Phase 7-3 시세·환율 수집 설계

작성일: 2026-12-01
상태: 설계 확정안. 수집 모듈(해석·검증·재시도·저장 SQL)과 모의 응답 시험을 작성했다. **0007을 개발 DB에 적용했다(2026-12-01, §9).** 수집 실행·배포는 하지 않았다.

## 1. 전체 구조
```
Cloudflare Cron(UTC) ──▶ mb-ingest Worker(별도 Worker, fetch 경로 없음)
                           │  공급자 호출(재시도·백오프) → 해석 → 검증 → 저장
                           ▼
                   Neon: mb_ingest 역할(공용 표만: instrument, instrument_price_daily, fx_daily, data_source, ingest_log)
                           ▲
사용자 API Worker(mb_api) ─┘ 읽기만: asset.instrument_id 로 연결된 공용 시세 + 직접 입력 가격(price_daily) + fx_daily
```

**권한 분리**
- 수집 Worker는 사용자 API와 **별개 Worker**다. 비밀값도 따로 둔다(`DATABASE_URL_INGEST`, 공급자 키).
- 사용자 API Worker에는 수집용 DB 계정이나 키가 없다.
- 수집 Worker에는 사용자 표 권한이 없다(0005, `mb_ingest`). 사용자 데이터를 읽을 수 없으므로 수집 대상은 공용 `instrument` 목록(활성)이다.

**공개 API 호출 원칙**
- Frankfurter와 Upbit에는 인증정보나 사용자 정보를 보내지 않는다. User-Agent만 일반 이름(`mb-collector/<버전>`)으로 보낸다.
- 공급자 키는 Tiingo는 헤더로, data.go.kr과 수출입은행은 쿼리 매개변수로 보낸다. 공급자가 쿼리 방식만 지원하기 때문이다.
- 요청 주소는 로그나 `ingest_log`에 남기지 않는다. 오류는 사유 코드와 종목 키만 남긴다(`errorSummary`).

**단계별 실행**
1. **7-3a(로컬):** `wrangler dev --test-scheduled`로 개발 DB에 수동 실행한다. `mb_ingest`는 임시 LOGIN, 키는 `.dev.vars`에 둔다.
2. **배포:** 별도 승인 후 수집 Worker를 배포하고 Cron을 등록한다. 운영 설계는 §17을 따른다.
   - 대안으로 비공개 GitHub Actions 예약 실행도 가능하지만, 기존 구조(Workers)를 우선한다.

## 2. 작업과 주기(UTC Cron, 무료 플랜 5개 중 4개 사용)
| 작업(job) | 대상 | 주기(KST) | Cron(UTC) | 내용 |
|---|---|---|---|---|
| `fx` | 보유 외화 통화 → KRW | 매일 07:30 | `30 22 * * *` | Frankfurter `latest` + 최근 7일 기간(누락 보충). 수출입은행 키가 있으면 교차 확인 |
| `crypto` | 활성 `UPBIT:*` | 매일 09:10 | `10 0 * * *` | 어제 봉이 09:00에 끝난 뒤 최근 3봉(끝난 것만) |
| `kr` | 활성 `KRX:*` | 화~토 14:00 | `0 5 * * TUE-SAT` | 공공데이터포털은 다음 영업일 13시 이후 제공 → 최근 10일 범위 조회로 휴일·지연 보충 |
| `us` | 활성 `US:*` | 화~토 08:00 | `0 23 * * MON-FRI` | 미국 장 마감(16:00 ET) 이후 Tiingo `startDate` = 최근 10일 |

- **중복 요청 방지:** 하루 1회만 실행한다. 각 실행은 "최근 N일" 범위로 한 번에 받는다(종목당 1회 호출).
  - 같은 값이 이미 있으면 DB가 갱신하지 않는다(`is distinct from`).
  - 무료 한도: Tiingo 하루 1,000, data.go.kr 1만, Upbit 초당 10. 예상 사용량은 종목 수 정도다.
- **Workers 무료 한도:**
  - 작업당 외부 호출은 공급자 N회 + DB 4~5회다. N은 30종목 이하로 묶는다. 넘으면 같은 Cron 안에서 다음 실행으로 넘긴다(`instrument` 순서 + 마지막 처리 위치).
  - CPU 10ms: 필요한 필드만 해석하고, 응답 크기가 큰 시장 전체 조회(KRX)는 쓰지 않는다.
- **백필(처음 연결할 때):** 사용자가 종목을 연결하면 다음 실행에서 최근 1년을 받는다.
  - Frankfurter와 data.go.kr은 기간 1회, Tiingo는 `startDate` 1회, Upbit은 200봉 2회다.
  - 수출입은행은 하루 1회 호출이라 백필에 쓰지 않는다.

## 3. 한 번의 실행 흐름
1. `expireStale`: 30분 넘게 `running`인 같은 작업 행을 `failed(stale_running)`로 정리한다.
2. `startRun`: `ingest_log (job, 'running')`을 넣는다. **0007의 부분 고유 색인** 때문에 이미 실행 중이면 23505가 나고, 이번 실행은 아무것도 하지 않고 끝낸다.
3. 대상 목록(`activeInstruments`, 통화 목록)을 읽고, 검증용 직전 저장값(`previousPrices`·`previousFx`)을 읽는다.
4. 공급자 호출: `fetchWithRetry`
   - 네트워크 오류·429·5xx는 1·2·4초(지터 포함)로 최대 4번 시도하고, `Retry-After`가 있으면 따른다.
   - 다른 4xx(인증·없는 종목)는 다시 시도하지 않는다.
   - 공급자 간격: Upbit 초당 10 미만, Tiingo 시간당 50 미만.
5. 해석(`providers.ts`)
   - 확인된 값만 저장 대상으로 넘긴다.
   - 해석할 수 없는 값은 사유와 함께 제외한다: `bad_response`·`bad_value`·`missing`·`incomplete`·`auth`·`quota`·`not_found`.
   - 휴일은 `empty`로 처리한다(오류 아님).
6. 검증(`validate.ts`): 같은 묶음 안 중복 제거, 미래 날짜 거부, 등록 안 된 종목 거부, **통화 불일치 거부**, **직전 값 대비 비정상 변동 보류**(주식·ETF 35%, 채권 20%, 코인 60%, 환율 10%, 기타 50%).
7. 저장(`store.ts`): 통과한 값만 한 트랜잭션으로 `upsertPrices`와 `upsertFx`를 실행한다. **실패한 종목은 아무것도 쓰지 않는다**(이전 정상 시세 그대로).
8. `finishRun`: `ok`·`partial`·`failed`와 저장 행 수, 오류 요약(사유 코드와 키만)을 남긴다.

## 4. 데이터 신뢰성
| 항목 | 처리 |
|---|---|
| 가격 기준 시각 `as_of` | 장 마감·봉 종료 시각이다. 국내 15:30 KST, 미국 16:00 ET, 코인 다음날 09:00 KST, ECB 16:00 CET(근사 15:00 UTC), 수출입은행 11:00 KST |
| 수집 시각 `fetched_at` | DB 기본값이다. 정정 반영 때 갱신한다 |
| 출처 `source_id` | `data_source` 행이다. 화면에 출처를 표시한다(공공누리·KRX 약관) |
| 통화 | 공급자 통화를 저장하고 `instrument.currency`와 다르면 거부한다. 앱 평가에서도 7-1 규칙대로 가격 통화가 자산 통화와 다르면 쓰지 않는다 |
| 가격 단위 | 1주·1코인 종가(수정 전). 환율은 1단위 = KRW이고, JPY(100)은 100으로 나눈다 |
| 신선도 | 7-1 규칙 그대로다(주식 7일·코인 2일·환율 7일이 지나면 미확인). 공급자가 오래된 날짜만 주면 실행 결과에 `stale` 경고를 남긴다 |
| 실패 | 저장하지 않는다. 화면은 마지막 정상 가격의 날짜로 "오래됨"이 되고, 0이나 추정값으로 바뀌지 않는다 |
| 중복 | PK가 (종목, 날짜, 출처)다. 같은 값은 갱신하지 않고, 다른 값(공급자 정정)만 갱신한다 |
| 과거 가격 | 지우지 않는다(`mb_ingest`에 삭제 권한 없음). 종목을 끄면(`is_active=false`) 수집만 멈춘다 |
| 진행 중 값 | 장중·진행 중 봉은 저장하지 않는다(`incomplete`) |

## 5. 자산 ↔ 공용 종목 연결
- **수집 목록(`instrument`)은 사용자 데이터와 분리된 공용 목록이다.**
  - 처음에는 소유자가 CLI로 추가한다(예: `KRX:005930 삼성전자 stock KRW datagokr 005930`).
  - 추가는 사용자 요청과 확인을 거친다. 다중 사용자가 되면 별도 요청 흐름을 둔다.
- **연결은 사용자가 화면에서 명시적으로 고른다.** 이름만으로 자동 연결하지 않는다.
  - 검증된 규칙으로 후보만 제시한다: 자산 `symbol`과 `exchange`가 종목 `source_symbol`과 같고, 통화가 같고, 종류가 맞을 때다.

| 자산 | 공용 종목 id | 출처·기호 | 통화 |
|---|---|---|---|
| 국내 주식 (exchange KRX, symbol 6자리) | `KRX:005930` | datagokr `005930` | KRW |
| 국내 ETF | `KRX:069500` | datagokr(증권상품) | KRW |
| 해외 주식·ETF (NASDAQ·NYSE·ARCA) | `US:AAPL`, `US:BRK-B` | tiingo `BRK-B`, alt `{"massive":"BRK.B"}` | USD |
| 암호화폐 (UPBIT) | `UPBIT:KRW-BTC` | upbit `KRW-BTC` | KRW |

- **API(구현 단계, `mb_api`):**
  - `GET /instruments`: 공용 목록 읽기
  - `PUT /assets/:id/instrument {instrument_id|null}`
  - 서버 검증: 종목이 존재하고 활성일 것, `instrument.currency = asset.currency`, 종류가 자산 유형과 맞을 것.
  - RLS 때문에 본인 자산만 바꿀 수 있다.
- **평가 우선순위:** 직접 입력 가격과 연결된 공용 시세 중 **더 최근 날짜**를 쓰고, 같은 날이면 직접 입력을 쓴다.
  - 첫 초안처럼 직접 입력을 항상 우선하면, 오래된 직접 입력이 새 시세를 영원히 가리는 문제가 있어 바꿨다.
  - `/portfolio`와 `/history`는 두 출처를 합쳐 `PriceQuote(source)`로 돌려준다. 7-1·7-2 계산 코드는 바뀌지 않는다.
- **기존 삼성전자 자산(예시):**
  - 실제 DB의 `symbol`·`exchange` 값은 이번에 바꾸거나 확인하지 않았다.
  - 0007 적용 후 사용자가 화면에서 `KRX:005930`을 직접 선택해 연결한다.
  - 기존 직접 입력 가격 1건은 그대로 남고, 더 최근 수집 시세가 생기면 그 값으로 평가된다.

## 6. 기존 기능 보존
- 직접 입력 가격(`price_daily`, `manual`)과 `PUT /prices`는 그대로 둔다. 수집 SQL은 `price_daily`에 쓰지 않는다(시험으로 확인).
- 성과 계산(7-1)과 배분(7-2) 엔진은 가격 목록만 받으므로 바뀌지 않는다. 출처 표시는 이미 있는 `PriceQuote.source`를 쓴다.
- 기존 거래·자산 데이터는 바꾸지 않는다. 연결 열(`asset.instrument_id`)은 NULL로 시작한다.

## 7. 작성한 코드와 시험(`workers/src/ingest/`)
| 파일 | 내용 |
|---|---|
| `normalize.ts` | 숫자(지수·0·음수 거부, 쉼표 제거), 날짜, KST 날짜, 단위 나눗셈 |
| `backoff.ts` | 재시도(429·5xx·네트워크만, Retry-After, 지수·지터) |
| `providers.ts` | Frankfurter·수출입은행·Upbit·공공데이터포털·Tiingo 요청 주소와 응답 해석 |
| `validate.ts` | 중복·미래 날짜·통화 불일치·등록 안 된 종목·비정상 변동, 신선도 |
| `store.ts` | 저장·실행 기록 SQL(0007 적용 전에는 실행하지 않음), 상태·오류 요약 |

`test/ingest.test.ts`는 16개로 모두 통과했다. 확인한 것:
- 정상 수신, 잘못된 응답(HTML·다른 base·XML 인증 오류), 누락, 오래된 가격, 중복
- 호출 제한(429·Retry-After), 네트워크 오류·5xx 백오프와 포기, 4xx 재시도 안 함
- 환율 단위 환산(JPY 100), 통화 불일치, 진행 중 봉·장중 값 제외
- 비정상 변동 보류, 직접 입력 가격 표 미사용, 같은 값 갱신 안 함
- 키가 주소에 없음(Tiingo), 오류 요약에 키·주소 없음

## 8. 남은 확인(구현 단계)
- 공공데이터포털 V2 경로·ETF 연산 이름: 키 발급 후 실제 응답으로 확인한다.
- 수출입은행 `result` 코드 의미: 키 발급 후 확인한다.
- Frankfurter v1 지속 기간: v2 ECB 전용 경로로 옮길지 결정한다.
- Tiingo 가입 시 카드 요구 여부: 요구하면 Massive Basic을 기본으로 바꾼다.
- ~~개정한 0007 초안의 DB 검증~~ → §9에서 임시 스키마 검증 후 적용했다.
- **평가 우선순위(최근 날짜 우선, 같은 날이면 직접 입력)는 앱·API 로직이다.** 0007(스키마)에는 들어 있지 않고 SQL 주석으로만 남겼다. 7-3.2에서 `/portfolio`·`/history`를 구현할 때 시험으로 확인한다.

## 9. 0007 개발 DB 적용 결과(2026-12-01)
**대상:** 개발 DB(`env/db.dev.env`의 `DATABASE_URL_DEV`, DB `neondb`). 운영 환경 파일·DB는 읽거나 쓰지 않았다.

**1. 사전 기록·백업:** 소유자 READ ONLY로 다음을 세션 임시 폴더에 JSON으로 저장했다(`pg_dump`가 없어 논리 내보내기).
- 앱·비공개 스키마 26개 표의 전체 데이터
- 구조: 열 229, 제약 285, 색인 55, 권한 88, 정책 80, 트리거 16
- 역할 상태와 적용 이력(0001~0006)
- 비교가 끝난 뒤 이 파일은 삭제했다. 비공개 스키마의 UID·서명 키가 들어 있기 때문이다.

**2. 사전 검증**
- 참조 대상(`data_source` 열·`kind` 허용값, `ingest_log`, `asset`, 역할)이 실제 스키마와 맞았다.
- `ingest_log`가 0행이라 새 부분 고유 색인과 충돌할 수 없었다.
- 기본 권한(default privileges)에 표 권한이 없었다. 따라서 새 표 권한은 0007에 쓴 것뿐이다.
- `mb_db` 시험(임시 스키마에 0001~0007 전체 적용, 끝나면 삭제)은 42/42 통과했다.
  - 다시 실행하면 할 일 없음, 바뀐 파일은 중단
  - 새 0007 시험: 역할별 권한, RLS 없음, PUBLIC 권한 없음, 중복 23505, 통화 형식·가격 0 23514, 없는 출처 23503, `mb_ingest` 삭제·사용자 표 42501, 실행 중 기록 중복 23505, `mb_api` 쓰기 42501, `asset → instrument` 단일 열·ON DELETE SET NULL
- 시험 기대값 3곳을 고쳤다.
  - 0004 외래키 시험: 공용 표(`instrument`) 참조를 `data_source`처럼 제외했다. 대신 0007 시험에서 따로 확인한다.
  - RLS 범위: RLS 없는 공용 표 목록에 새 표 2개를 더했다.
  - numeric 비교 방식을 바꿨다.
- 남은 시험용 임시 스키마는 0개다.

**3. 적용:** `dart run mb_db:db migrate --env dev`로 0007을 적용했다(417ms, 오류 없음, `db/applied/dev.jsonl` 기록). 마이그레이션 도구는 파일 하나를 한 트랜잭션으로 실행하므로, 중간에 실패하면 통째로 되돌려진다.

**4. 적용 후 구조:** 기존 객체가 사라지거나 바뀐 것은 0이다.

| 구조 | 추가 |
|---|---|
| 열 | 17 |
| 제약 | 28 |
| 색인 | 5 |
| 권한 | 8 |
| RLS 대상 표(둘 다 꺼짐) | 2 |
| 정책·트리거 | 0 |

- 색인: `instrument_pkey`, `instrument_price_daily_pkey`(종목·날짜·출처 = 중복 수집 방지), `instrument_price_daily_date`, `asset_instrument`(부분), `ingest_log_one_running`(부분 고유)
- 제약: 통화 `^[A-Z]{3}$`, `close > 0`, 종목 id 형식, `kind` 허용값, 출처 외래키, `asset.instrument_id → instrument` ON DELETE SET NULL
- 가격 날짜는 `date` 형식이다. 미래 날짜 거부는 수집 검증(`validate.ts`)에서 한다.
- 출처: `datagokr`·`frankfurter`·`koreaexim`·`krx`·`tiingo`·`upbit` 6행을 추가했다. 기존 `manual`은 그대로다.

**5. 권한(실제 스키마, `has_table_privilege`로 확인, LOGIN 없이)**

| 역할 | `instrument`·`instrument_price_daily` | 사용자 표 10개 | LOGIN |
|---|---|---|---|
| `mb_api` | SELECT만 | (기존 그대로) | 꺼짐 |
| `mb_ingest` | SELECT·INSERT·UPDATE(DELETE·TRUNCATE 없음) | 권한 없음(account·asset·txn·txn_revision·price_daily·settings_history·target_allocation·risk_policy·monthly_plan·plan_item) | 꺼짐 |
| PUBLIC | 없음 | | |

- RLS는 두 공용 표 모두 꺼짐(설계대로).
- **역할로 실제 쓰기를 시도해 본 시험은 임시 스키마에서만 했다.** 실제 스키마에는 LOGIN을 켜지 않았으므로 권한 카탈로그로만 확인했다.

**6. 기존 데이터 보존**
- 그 밖의 기존 23개 표는 행 수와 체크섬이 같다(계좌 1, 거래 6, 수정 이력 3, 직접 입력 가격 1, 활성 사용자 1, 계획 관련 0 등).
- `asset`(1행): 기존 열 값이 같고, 새 열 `instrument_id`만 NULL로 생겼다. 삼성전자 `meta`도 그대로다.
- `data_source`: 기존 `manual` 행은 그대로이고 6행이 추가됐다.
- `schema_migrations`: 기존 6행은 그대로이고 0007이 추가됐다.
- 새 표는 0행이다. 시세를 수집하거나 넣지 않았다. 삼성전자와 `KRX:005930`도 연결하지 않았다.

**7. 적용 후 회귀**
- `mb_db`의 실제 스키마 읽기 전용 시험 1/1 통과
- Workers 실제 스키마 시험(API SQL `EXPLAIN`·RLS) 10/10 통과

**8. 보안 정리**
- `mb_api`·`mb_ingest` 모두 NOLOGIN이다. 이번 작업에서 LOGIN을 켜지 않았다(`mb_api` 비밀번호는 지난번 정리 때 NULL로 만들었고, 이번에 바꾸지 않았다).
- `.dev.vars` 없음. `env/db.dev.env`에는 `DATABASE_URL_DEV`만 있다.
- 비밀값 검사(264개 파일): 실제 비밀값 0건이다. 백업 JSON 2개를 지우기 전에는 검사에 걸렸고, 지운 뒤 다시 검사했다.
- 조사 단계에서 남은 웹 페이지 임시 파일 3개를 삭제했다. 서버·프로세스는 띄우지 않았다(8787·5180 대기 0).
- **되돌리기(필요할 때, 미실행):** 새 표에 데이터가 없는 동안에는 다음 순서로 되돌릴 수 있다. 이 SQL은 실행하지 않았다.
  1. `drop index ingest_log_one_running`
  2. `alter table asset drop column instrument_id`
  3. `drop table instrument_price_daily, instrument`
  4. 추가한 출처 6행 삭제
  5. `schema_migrations`에서 0007 행 삭제

## 10. 7-3.2 구현 결과(2026-12-02, 코드·시험만)
실제 DB 연결·쓰기, 수집, 역할 LOGIN, 배포, Cron 활성화, 키 등록은 하지 않았다. 시험은 모두 모의 DB·모의 응답이다.

### 수집 전용 Worker(`wrangler.ingest.jsonc`, `src/ingest/worker.ts`)
- **분리:** 이름(`my-buffett-ingest`), 진입점, 비밀값을 사용자 API Worker와 나눴다.
  - 번들 확인(`wrangler deploy --dry-run`, 배포 없음): 사용자 API 번들에는 수집 코드가 없고, 수집 번들에는 사용자 인증(Firebase 검증·`mb_begin_request`) 코드가 없다.
  - 사용자 API 설정에는 Cron이나 수집 비밀값이 없다(시험).
- **진입점**
  - `scheduled`: Cron 문자열 → 작업 하나만 실행. 알 수 없는 Cron은 무시하고, DB 설정이 없으면 실행하지 않는다.
  - 관리자 경로: `ADMIN_TOKEN` Bearer 토큰이 필요하다(상수 시간 비교, 토큰 미설정이면 503). `workers_dev: false`라 공개 주소가 없다.
    - `POST /admin/run?job=` 수동 실행
    - `GET /admin/runs` 실행 기록
    - `GET|POST /admin/instruments`, `PATCH /admin/instruments/:id` 종목 관리
- **실행(`run.ts`):** §3 흐름을 그대로 구현했다.
  - `ingest_log` 잠금(23505 → skipped)
  - 종목마다 독립 호출(한 종목 실패가 다른 종목을 멈추지 않음)
  - 재시도·검증, 통과한 값만 한 트랜잭션으로 저장, 결과 기록(사유 코드·키만)
  - 실패한 대상은 쓰지 않으므로 이전 정상 시세가 그대로 남는다.
  - 저장값이 없는 종목의 백필은 PC 스크립트만 한다. 일별 Worker는 실행당 10개이며 배치를 돌린다(§17.3, §18).
- **비밀값(배포 단계):** `DATABASE_URL_INGEST`(mb_ingest), `ADMIN_TOKEN`, `DATAGOKR_KEY`, `TIINGO_KEY`, `KOREAEXIM_KEY`(선택). 사용자 API Worker에는 넣지 않는다.

### Cron(UTC) ↔ KST
| 작업 | KST | Cron(UTC) |
|---|---|---|
| 환율 `fx` | 매일 07:30 | `30 22 * * *`(전날) |
| 코인 `crypto` | 매일 09:10 | `10 0 * * *` |
| 국내 `kr` | 화~토 14:00 | `0 5 * * TUE-SAT` |
| 미국 `us` | 화~토 08:00 | `0 23 * * MON-FRI`(전날) |

- 요일은 이름으로 쓴다. Cron 구현마다 숫자 1이 일요일인지 월요일인지 다를 수 있기 때문이다.
- 시험에서 2주 동안 1분 단위로 일치 시각을 계산해 KST로 바꿨고, 위 일정과 정확히 같았다. `wrangler.ingest.jsonc`의 crons와 작업 표가 같은지도 확인한다.
- **배포 후 Cloudflare 대시보드의 "다음 실행 시각"으로 한 번 더 확인한다**(요일 이름 범위 지원은 실제 환경에서 확인 필요).

### 공용 종목 등록(`src/ingest/registry.ts`, 관리자 경로)
- **id 규칙:** `<거래소>:<거래소 공식 기호>`(예: `KRX:005930`, `NASDAQ:AAPL`, `NYSE:BRK.B`, `UPBIT:KRW-BTC`).
  - 0007에 국가·거래소 열이 없어서 거래소를 id 접두어로 관리한다.
  - 거래소마다 국가·통화·허용 종류·출처가 정해진다(KRX→KR·KRW, NASDAQ/NYSE/ARCA→US·USD, UPBIT→KR·KRW).
  - 설계 초안의 `US:` 접두어 대신 거래소 이름을 쓴다.
- **출처별 기호는 따로 둔다.**
  - 기본 출처 기호는 `source_symbol`(예: Tiingo `BRK-B`), 대체 출처 기호는 `alt_symbols`(예: `{"massive":"BRK.B"}`)에 둔다.
  - id의 공식 기호를 공급자 표기로 덮어쓰지 않는다.
- **검증**
  - 필수 값
  - 통화: 거래소 통화와 다르면 거부한다
  - 종류·출처·출처별 기호 형식(Tiingo는 하이픈, Massive는 점)
  - 대체 출처: 허용 목록에 있어야 하고 기본 출처와 같으면 안 된다
- **중복 방지:** 같은 (출처, 기호)나 같은 대체 기호가 이미 있으면 409이고, id 중복도 409다.
- **수정:** 이름·활성·대체 기호만 바꿀 수 있다. id·통화·출처는 바꾸지 않는다(이력과 어긋나지 않게).

### 사용자 자산 ↔ 공용 종목 연결(`src/instruments.ts`, mb_api)
| 경로 | 내용 |
|---|---|
| `GET /instruments?q&currency&kind&limit` | 활성 종목 검색(읽기만) |
| `GET /assets/:id/instrument` | 연결 상태 |
| `PUT /assets/:id/instrument {instrument_id|null}` | 연결·변경·해제 |

- **연결 조건:** 하나의 UPDATE 안에서 검사한다. 종목이 있고 활성, 통화가 같음, 종류가 자산 유형과 맞음, 본인의 다른 자산이 같은 종목에 연결돼 있지 않음.
- **거부 응답**

| 상황 | 응답 |
|---|---|
| 다른 사용자 자산(RLS로 0행)·없는 자산 | 404 |
| 없는 종목 | 404 `instrument_id` |
| 통화 불일치 | 409 `currency_mismatch` |
| 종류 불일치 | 409 `kind_mismatch` |
| 수집 중단된 종목 | 409 `instrument_inactive` |
| 다른 자산에 이미 연결됨 | 409 `already_linked` |

- 사용자 API는 공용 종목에 쓰지 않는다(SQL 검사 시험).
- 404 응답에도 `field`를 함께 보내도록 오류 응답을 넓혔다. 기존 404에는 `field`가 없으므로 기존 응답은 그대로다.
- **화면:** 자산 상세의 "자동 시세 연결(선택)" 카드.
  - 연결 상태(이름·id·거래소·통화·종류·출처 기호)를 보여 준다.
  - 같은 통화만 검색하고, 결과에 식별 정보를 함께 보여 준다(예: 삼성전자와 삼성전자우를 id로 구분).
  - 연결·변경·해제가 가능하다. 연결은 강제하지 않는다.
  - 삼성전자는 자동으로 연결하지 않는다.

### 직접 입력 + 자동 시세 합치기(`mb_core` `price_select.dart`)
- 한 함수 `mergePriceQuotes`를 포트폴리오(최신: `latestPriceQuotes`)와 성과 분석(날짜별)이 함께 쓴다.
  1. (자산, 날짜)마다 하나만 남긴다. 같은 날은 직접 입력이 이기고, 직접 입력이 여럿이면 가장 늦게 입력한 값을 쓴다.
  2. 같은 날 자동 시세가 여러 출처면 가장 늦게 수집한 값을 쓴다.
  3. 통화가 자산과 다른 자동 시세와 연결이 풀린 자산의 자동 시세는 버린다(합산하지 않음).
  4. 날짜가 다른 값끼리는 더 최근 날짜를 쓴다. 과거 평가는 그날 이전 값만 쓰므로 나중에 수집한 가격이 과거로 거슬러 쓰이지 않는다.
  5. 값을 만들지 않는다. 가격·환율이 없으면 기존 7-1 미확인 규칙을 따르고, 오래된 값은 기존 stale 판정을 따른다.
- **API**
  - `/portfolio`: 기존 키는 그대로이고 `auto_prices`(연결된 본인 자산의 출처별 최신 자동 시세)를 더했다.
  - `/history`: `auto_prices`(기간 안 날짜별·출처별)와 `auto_truncated`를 더했다.
  - 자산 응답에 `instrument_id`, 직접 입력 가격에 `fetched_at`을 더했다.
  - 선택은 서버가 아니라 앱에서 한 함수로 한다. 두 화면이 서로 다른 가격을 고를 수 없다.
- **화면:** 가격 카드에 "자동 수집(출처) · 수집 날짜" 또는 "직접 입력"을 표시한다.

### 시험
| 항목 | 결과 |
|---|---|
| mb_core | 35/35(시세 합치기 8개 추가) |
| Workers(모의) | `tsc` 문제 없음, 130/130(수집 Worker 12개, 연결·API 7개 추가). 기존 `/portfolio` 시험 기대값 1곳을 `auto_prices` 추가에 맞춰 고쳤다 |
| Flutter | analyze 문제 없음, 48/48(자동 시세 평가·출처 표시·검색·연결 요청 2개 추가) |
| Worker 번들 | 두 Worker 모두 `--dry-run` 성공 |
| 웹 release 빌드 | 빌드 폴더를 지우고 새로 빌드, 필수 파일 확인, DB 정보 0건 |
| 비밀값 검사 | 실제 비밀값 0건 |

- **실행하지 않은 시험(DB 연결 금지):** 실제 스키마 `EXPLAIN`(`neon-real`, 새 SQL 표본은 추가해 둠), 실제 DB 통합(`phase7-real`·`phase72-real`·`mb-api-real`·`phase6-real`), `mb_db` 임시 스키마 보안 시험.
- **보안 상태:** 이번에 DB에 연결하지 않아 역할 LOGIN 상태를 다시 확인하지는 않았다. 바꾸지도 않았다(직전 확인: 둘 다 NOLOGIN).

### DB 변경 제안(0008 후보, 이번에 만들지 않음)
1. `create unique index instrument_source_symbol on instrument (source_id, source_symbol)`: 지금은 등록 SQL이 같은 문장 안에서 중복을 검사한다. 1인 운영에서는 충분하지만, 동시 등록까지 DB가 막으려면 필요하다.
2. (선택) `instrument.country`·`exchange` 열: 지금은 id 접두어와 거래소 규칙으로 정한다. 같은 거래소 접두어로 다른 나라를 다룰 일이 생기면 필요하다.
3. 대체 기호(`alt_symbols`) 중복의 DB 수준 보장: 필요하면 별도 표(`instrument_symbol (instrument_id, source_id, symbol, unique(source_id, symbol))`)로 바꾸는 방안이 있다.

## 11. 7-3.3 실제 개발 DB 통합·수집 결과(2026-12-02)
**대상:** 개발 DB(`DATABASE_URL_DEV`)만. 운영 접근, 배포, Cron 등록, 키·관리자 토큰 등록, 국내·미국 수집, 마이그레이션은 하지 않았다.

### 사전 점검·백업(실제 DB)
- 대상 확인: env 파일에는 `DATABASE_URL_DEV`만 있다(운영 env 파일 없음). 적용 이력은 0001~0007이다.
- **백업:** `pg_dump`가 없어 소유자 READ ONLY 한 트랜잭션으로 28개 표의 데이터와 구조를 JSON으로 내보냈다(구조: 열·제약·색인·권한·RLS·정책·트리거·함수 해시·역할).
- **완전성 확인**
  - 같은 트랜잭션의 표별 `count(*)`와 내보낸 행 수가 일치했다(불일치 0).
  - 파일 재읽기·사본·SHA-256이 일치했다.
  - 복구 경로: 구조는 마이그레이션 0001~0007, 데이터는 JSON.
- 백업은 최종 대조가 끝난 뒤 삭제했다. UID·서명 키가 들어 있기 때문이다.

### 실제 스키마·권한(실제 DB)
- **소유자 READ ONLY `EXPLAIN`** 12/12 통과: API SQL, 자동 시세·종목 연결 SQL, 수집·등록 SQL(`INGEST_SQL`·`REGISTRY_SQL`)이 실제 0007 스키마와 맞는다.
- **`mb_ingest` 실제 접속**(임시 LOGIN)
  - `current_user = mb_ingest`, 공용 표를 읽을 수 있다.
  - `instrument_price_daily`·`instrument`·`fx_daily` DELETE는 42501이다(`where false` — 권한 단계에서 거부되고 데이터에 닿지 않음).
  - 사용자 표 6개 SELECT와 `mb_begin_request`는 42501이다.
- **역할**
  - 시작 전: 둘 다 NOLOGIN
  - 시험 중: `mb_ingest`만 LOGIN(`mb_api`는 NOLOGIN 유지)
  - 끝난 뒤: 둘 다 NOLOGIN·PASSWORD NULL, 쓰던 `mb_ingest` 비밀번호로 접속하면 거부

### 수집 대상 등록(실제 DB, `mb_ingest`)
- 등록 도구와 같은 검증(`validateInstrument`)과 SQL로 `UPBIT:KRW-BTC`(비트코인)·`UPBIT:KRW-ETH`(이더리움)를 등록했다(KRW·crypto·upbit).
- 같은 (출처, 기호)를 다시 등록하면 0행이다(중복 방지).
- **유지한다**(실제 수집 대상).

### 실제 수집(실제 API → 실제 DB, 수집 Worker 로컬 실행)
`wrangler dev -c wrangler.ingest.jsonc --test-scheduled`로 Cron 경로를 직접 호출했다. 관리자 토큰은 쓰지 않았다.

| 실행 | 결과 |
|---|---|
| 환율 Cron(`30 22 * * *`) | `ok`, USD·JPY·EUR 각 255행(2025-12-02~2026-12-01, 1년 백필) |
| 코인 Cron(`10 0 * * *`) | `ok`, BTC·ETH 각 199행(2026-05-17~2026-12-01). 받은 200봉 중 진행 중인 오늘(KST 12-02) 봉은 제외 |
| 같은 Cron 재실행 | `ok`, 평소 범위(환율 15·코인 6값)만 받았고 저장된 행 수 변화 없음 |

- **Frankfurter**
  - 저장된 환율에 주말 날짜가 없다(응답 날짜로 저장).
  - 방향은 1 외화 = KRW다(USD 약 1,330).
  - 같은 날·통화 중복이 없고, 미래 날짜가 없다.
- **Upbit**
  - KRW·양수·범위 확인. 최신 날짜는 오늘(KST)보다 이르다(끝난 봉만).
  - 같은 종목·날짜·출처 중복이 없다.
- Worker 로그에는 개수·상태만 남았다(키·주소 없음).

### 실패·안전성(모의 응답 + 실제 DB, `phase73b-real.test.ts` 9/9)
| 시험 | 결과 |
|---|---|
| 실제 재실행(실제 API) | 기존 행 그대로, 새 행은 새로 끝난 날짜만 |
| 네트워크 오류 계속(재시도 후 포기) | `failed`, 환율·시세 스냅샷 변화 없음 |
| 한 종목 실패(ETH 503) | BTC는 계속(`partial`), 기존 값 보존 |
| 비정상 가격 | BTC 최근 값을 1원으로 바꾸려는 응답은 `suspicious_jump`로 보류, 저장값 그대로 |
| 동시 실행 | 실제 부분 고유 색인으로 `skipped`, 공급자 호출 0 |
| `/portfolio`·`/history` SQL·RLS | 아래 참고 |
| 정리 | 이 시험의 모의 실행 기록만 삭제(소유자), 실제 수집 기록은 보존 |

**`/portfolio`·`/history` SQL·RLS 시험 방법**
- 소유자 연결에서 되돌리는 트랜잭션을 열고, 그 안에서 `mb_api` 역할로 바꿔 실제 SQL을 실행했다. `mb_api` LOGIN은 켜지 않았다.
- 결과
  - 사용자 컨텍스트가 없으면 자산·자동 시세가 0행이다.
  - 시험 자산을 BTC에 연결하고 변경할 수 있다.
  - 자동 최신 시세와 기간 이력이 저장값과 정확히 같다.
  - 직접 입력 가격은 따로 온다.
  - `mb_api`로 공용 종목을 수정하면 42501이다.
- 시험 자산·연결·역할 전환은 모두 되돌렸다.
  - 소유자에게 남은 `mb_api` 구성원 자격은 0005 때 PostgreSQL이 자동으로 만든 admin 자격(set·inherit false)뿐이다.
  - 처음 시험 기대값이 이것을 고려하지 않아 한 번 실패했다. "전환 가능한 자격 없음"으로 고친 뒤 통과했다.

### 앱 계산 반영(실제 저장 데이터 + 가상 자산, 임시 Dart 시험 3/3, 실행 후 삭제)
- 실제 BTC 시세로 최신 평가는 더 최근 자동 값(12-01), 같은 날(11-01)은 직접 입력이었다.
- 과거(07-01) 평가는 그날 값만 썼다(미래 소급 없음). 공백 없이 TWR이 계산됐다.
- 실제 USD 환율로 미국 자산 FX 상태는 `current`이고, 가격 효과 + 환율 효과 = 원화 평가 손익이다. 주말은 직전 영업일 환율을 쓴다.
- **사용자의 실제 자산은 연결하지 않았으므로**, 실제 사용자 화면의 `/portfolio` 응답에는 아직 자동 시세가 없다(`auto_prices` 빈 배열).

### 발견·수정
- **같은 날 저장값 정정 검증 누락:** 직전 값 비교가 "직전 날짜 < 받은 날짜"일 때만 동작했다. 그래서 같은 날 값을 크게 바꾸는 응답(공급자 정정·오류)이 검사 없이 덮어쓸 수 있었다.
- `validate.ts`를 "≤"로 고치고 모의 시험을 추가했다. 실제 DB 시험에서 1원 응답이 보류되는 것을 확인했다.

### 기존 데이터 보존(백업과 대조)
- **기존 행이 바뀌거나 사라진 표: 없음.** 구조 변화도 없다. 계좌·자산·거래·수정 이력·직접 입력 가격·사용자·서명 키·데이터 출처·마이그레이션 기록이 모두 그대로다.
- 추가된 것(공용 표만)

| 표 | 추가 |
|---|---|
| `fx_daily` | 765 |
| `instrument` | 2 |
| `instrument_price_daily` | 398 |
| `ingest_log` | 6(실제 실행, 모두 `ok`) |

### 보안 정리
- 수집 Worker를 종료했다(8787·8788·5180 대기 0). 실행 중인 수집은 0이다.
- `mb_ingest`·`mb_api` 모두 NOLOGIN·PASSWORD NULL이다.
- `MB_INGEST_PASSWORD`와 `.dev.vars`를 삭제했다. `env/db.dev.env`에는 `DATABASE_URL_DEV`만 있다.
- 비밀값 검사(임시 비밀번호 원문 포함)
  - 삭제 전: `.dev.vars`와 백업 파일만 걸렸다.
  - 삭제 후: 실제 비밀값 0건(시험 코드의 가짜 값 3건만).
- 백업, 로컬 Worker 로그, 공용 데이터 내보내기 파일, 임시 Dart 시험을 삭제했다.

### 시험 집계
| 구분 | 결과 |
|---|---|
| 실제 DB | 스키마 `EXPLAIN` 12/12, A 3/3, B 9/9(1개는 기대값 수정 후 재실행 통과) |
| 실제 API | Frankfurter·Upbit 수집·재실행 |
| 모의 | Workers 131/131 |
| 실제 데이터로 앱 계산 | 3/3(임시) |

## 12. 7-3.4 국내·미국 공급자 연동 구현(2026-12-02, 코드·모의 시험만)
실제 키 발급·등록, 실제 공급자 호출, DB 접속, 배포는 하지 않았다. 모든 결과는 **모의 응답 기준**이다. 실제 응답 형식은 키 발급 뒤(다음 단계) 확인해야 한다.

### 기존 구조 재사용
- 출처별 어댑터(주소 + 응답 해석) → 공통 검증(`checkQuotes`: 미래 날짜·통화·비정상 변동·중복) → 공통 저장(같은 값은 갱신 없음) → 실행 기록.
- 작업마다 Cron이 따로라서, 한 공급자의 오류가 다른 공급자 작업을 멈추지 않는다. 한 작업 안에서도 종목별로 독립 실행한다.

### 공공데이터포털(국내 주식·ETF)
- **경로:** 종목 종류에 따라 고른다. ETF는 증권상품 시세 `GetSecuritiesProductInfoService_V2/getETFPriceInfo_V2`, 그 밖은 주식 시세 `GetStockSecuritiesInfoService_V2/getStockPriceInfo_V2`(7-3.4c에서 활용신청 요청주소로 확인, §14).
  - 이전에는 ETF도 주식 경로로 보내 찾지 못하는 문제가 있었다.
- **행 수:** 기간에 맞춘다(최소 30, 최대 1,000, 1년 백필 371). 이전 30행 고정이면 1년 백필이 잘렸다.
  - 응답의 `totalCount`가 받은 행보다 크면 `missing/truncated`로 기록한다.
- **결과 코드:**

| 코드 | 처리 |
|---|---|
| 03(NODATA) | 자료 없음(휴장일·제공 전, 오류 아님) |
| 20·30·31·32 | 인증 오류 |
| 22 | 한도 초과 |
| 그 밖 | 응답 오류 |

  - JSON 대신 XML로 오는 인증 오류도 인증 오류로 처리한다.
- **식별:** `likeSrtnCd`는 부분 일치라서 단축코드가 정확히 같은 행만 쓴다. 종목 id는 등록값(`KRX:<코드>`)을 쓴다.
- **거래일·지연**
  - 주말 날짜는 거부한다.
  - 오늘(KST) 날짜는 장 마감 15:30 전이면 진행 중으로 저장하지 않는다.
  - 미래 날짜는 검증 단계에서 `future_date`로 거부한다.
  - 제공은 다음 영업일 13시 이후라서 작업은 화~토 14:00 KST에 최근 10일 범위로 받는다.
- **인증키:** data.go.kr은 Encoding·Decoding 두 형태를 준다. Encoding 값을 넣어도 한 번 풀어서 다시 한 번만 인코딩한다(두 번 인코딩되면 인증 실패).

### Tiingo(미국 주식·ETF)
- **날짜:** 거래소 현지(뉴욕) 거래일이다.
- **완료 판정:** 그날 17:30 ET(일별 종가 준비 시각) 전이면 진행 중이고, 기준 시각은 장 마감 16:00 ET다.
  - 미국 서머타임(3월 둘째 일요일 ~ 11월 첫째 일요일 UTC-4, 그 밖 UTC-5)을 반영했다.
  - 이전 고정값(UTC 21:00)은 겨울에 장 마감과 같은 시각이라, 처리 전 값을 저장할 수 있었다.
- **거부:** 주말 날짜, 0 이하, 빈 응답(자료 없음), 없는 종목(`not_found`), 401·403(인증)
- **종가:** 수정 전(raw)을 쓴다.
- **기호:** 공식 기호(id `NYSE:BRK.B`)와 Tiingo 기호(`BRK-B`)를 분리하고, 요청 주소에는 소문자로 넣는다. 키는 헤더(`Authorization: Token …`)로만 보낸다.
- **한도:** 무료 시간당 50회라서 작업당 최대 30종목이다.

### 키가 없을 때
- `kr`·`us` 작업은 해당 키(`DATAGOKR_KEY`·`TIINGO_KEY`)가 없으면 **DB 잠금·실행 기록·외부 호출 없이 `skipped`**로 끝난다. 로그에는 `reason: missing_key`만 남는다.
  - 이전에는 매일 `failed` 기록이 쌓였다.
- 환율·코인 작업은 키가 필요 없어 영향이 없다.
- 키는 Worker 환경변수·Secret(`env`)으로만 읽는다. 소스·시험·로그·문서에 실제 키는 없다(문자열 형태 검색으로 확인).

### 종목 등록 확장
- 거래소를 추가했다: `AMEX`(NYSE American, 주식·ETF), `BATS`(Cboe BZX, ETF).
- 출처 기호를 생략하면 공식 기호에서 만든다(Tiingo `BRK.B`→`BRK-B`, data.go.kr은 같은 코드).
- 국내 ETF는 `KRX:<코드>` kind `etf`로 등록하면 증권상품 경로로 수집된다.

### `/portfolio`·`/history` 호환
- 국내·미국 시세도 같은 표(`instrument_price_daily`)와 같은 연결 구조로 들어간다. 자동 시세 합치기(`mergePriceQuotes`: 최근 날짜 우선, 같은 날 직접 입력, 통화 불일치 제외)와 7-1 환율 평가를 그대로 쓴다(코드 변경 없음).
- 미국 자산은 USD 시세 + `fx_daily` USD 환율로 평가한다(7-3.3 실제 USD 환율 시험과 같은 경로).

### 모의 시험
- `test/ingest-kr-us.test.ts` 15개(새로 작성)
  - 공공데이터포털: 정상, 빈 응답 3종, 잘못된 기호, 오류 코드 7종, 주말·진행 중·미래, 잘림·잘못된 가격, ETF 경로·행 수·키 인코딩
  - Tiingo: 서머타임 경계 4개, 완료 판정(여름·겨울), 빈 응답·없는 종목·주말·0원·미래, 기호·헤더
  - 작업: 국내 주식·ETF 경로, 미국 저장, 통화 불일치, 비정상 변동, 네트워크 오류·401, 다른 공급자 영향 없음, 키 없음
  - 등록: 국내·미국 거래소 확장
- 기존 시험 기대값 4곳을 새 규칙에 맞춰 고쳤다.
  - 모의 날짜 2개가 토요일이어서 평일로 바꿨다.
  - 키 없음의 기대값을 `failed`에서 `skipped`로 바꿨다(의도한 동작 변경).
- 첫 구현에서 미래 날짜가 "진행 중"으로 분류돼 `future_date` 보고가 빠지는 문제를 시험이 찾았다. 그날이 시작된 뒤에만 진행 중으로 보도록 고쳤다.
- 전체: Workers 146/146(타입 검사 통과, 실제 DB 시험 제외), mb_core 35/35, Flutter analyze 문제 없음·48/48, 웹 release 빌드 성공, 수집 Worker 번들 성공. 비밀값 0건.
- 기존 `firebase-real` 시험(구글 공개 인증서 조회, 시세 공급자 아님)은 이번 회귀에 포함돼 실행됐다.

## 13. 7-3.4b 실제 공급자·개발 DB 결과(2026-12-02)
**대상:** 개발 DB만. 운영 접근, 배포, Cron, 유료 서비스, 관리자 토큰, 사용자 자산 연결은 하지 않았다. 키는 사용자가 로컬 `.dev.vars`에 직접 넣었고, 이 작업에서는 존재·형식만 확인했다(값 출력 없음).

### 사전 상태·백업(실제 DB)
- 백업: 28개 표 1,199행을 소유자 READ ONLY JSON으로 받았다. 표별 행 수·사본·해시가 일치했다.
- 키를 넣은 뒤 다시 대조했을 때 백업 이후 변경이 없었다.
- 역할은 시작 전 둘 다 NOLOGIN이었다. 시험 중에는 `mb_ingest`만 LOGIN이었고 `mb_api`는 NOLOGIN을 유지했다.
- `mb_ingest` 실제 권한을 다시 확인했다: 공용 표 읽기·쓰기 가능, 삭제·사용자 표·`mb_begin_request`는 42501.

### Tiingo(미국) — 실제 확인·수집 완료
| 항목 | 실제 확인 |
|---|---|
| 경로 | `https://api.tiingo.com/tiingo/daily/<기호 소문자>/prices?startDate=YYYY-MM-DD` |
| 인증 | `Authorization: Token <키>` 헤더(주소에 키 없음) |
| 응답 | JSON 배열 |
| 필드 | `date`(예 `2026-12-01T00:00:00.000Z` — 뉴욕 거래일), `close`(수정 전 종가, USD), `high`·`low`·`open`·`volume`, `adjClose`·`adjHigh`·`adjLow`·`adjOpen`·`adjVolume`, `divCash`, `splitFactor` |
| 없는 종목 | HTTP 404 `{"detail":"Error: Ticker 'ZZZZZQ' not found"}` → `not_found` |

- 응답 확인 결과: AAPL·SPY 모두 200, 최근 6거래일이 왔다(주말 없음). 확인된 종목만 등록했다.

| id | 종류 | 통화 | 출처 기호 |
|---|---|---|---|
| `NASDAQ:AAPL` | stock | USD | tiingo `AAPL` |
| `ARCA:SPY` | etf | USD | tiingo `SPY` |

- **실제 수집**(수집 Worker 로컬 실행, 미국 Cron `0 23 * * MON-FRI` 경로)
  - `ok`, **502행**(AAPL·SPY 각 251거래일, 2025-12-02~2026-12-01, 종목당 1회 호출로 1년)
  - 같은 Cron 재실행: 평소 범위 12값만 받았고 저장 행 수 변화 없음(중복 없음)
- **Tiingo 실제 호출 횟수(합계 10):** 응답 확인 3(AAPL·SPY·없는 종목), 수집 2, Worker 재실행 2, 시험 재실행 2, 부분 실패 시험의 AAPL 1. 무료 한도(시간당 50) 안이다.

### 공공데이터포털(국내) — 중단(경로 확인 필요)
- **실제 응답:** 주식(`/1160100/GetStockSecuritiesInfoService_V2/getStockPriceInfo`)과 ETF(`/1160100/GetSecuritiesProductInfoService_V2/getETFPriceInfo`) 모두 HTTP 400이었다.
  - 본문: `{"OpenAPI_ServiceResponse":{"cmmMsgHeader":{"errMsg":"NO_OPENAPI_SERVICE_ERROR","returnAuthMsg":"해당 오픈API 서비스가 없거나 폐기됨","returnReasonCode":"12"}}}`
  - 키는 Decoding 형태로 인식됐고 한 번만 인코딩됐다.
  - 인증 오류(30 등)가 아니라 **서비스 경로 오류(12)**다.
- **공식 목록 확인**(data.go.kr 15094808·15094806 페이지)
  - End Point는 `https://apis.data.go.kr/1160100/GetStockSecuritiesInfoService_V2`, `.../GetSecuritiesProductInfoService_V2`로 우리 기본 경로와 같다.
  - 상세기능(오퍼레이션)의 **영문 이름은 페이지에 표시되지 않았다**("1. 주식시세", "1. ETF시세"만).
  - 요청 변수(`serviceKey`·`numOfRows`·`pageNo`·`resultType`·`beginBasDt`·`endBasDt`·`likeSrtnCd`·`isinCd` 등)는 우리 구현과 같다.
  - 응답 항목 이름은 페이지에 없었다.
- **판단:** 오퍼레이션 이름이 다르거나, 활용신청 상태가 해당 서비스와 맞지 않을 수 있다. 원인을 하나로 특정할 수 없어 중단 조건("원인 불명", "임의 URL 우회 금지")에 따라 **국내 수집·등록을 하지 않았다.**
  - 국내 Cron도 실행하지 않았다(실패 호출만 쌓이므로).
  - 공공데이터포털 실제 호출은 4회(주식·ETF·주말 조회·진단 1회)이고 모두 오류 응답이다. 저장된 것은 없다.

### 안전성·앱 반영(실제 DB, `phase734b-real` 7 통과 + 1 건너뜀)
| 시험 | 결과 |
|---|---|
| 저장 시세 | 평일만, USD·양수, 17:30 ET 전 값 없음, 중복 없음 |
| 실제 재실행 | 기존 행 그대로 |
| 이상치 | AAPL 최근 값을 1달러로 바꾸려는 응답 → `suspicious_jump` 보류, 저장값 그대로 |
| 실패 격리 | SPY만 503 → AAPL 계속(`partial`). 네트워크 오류·401 → `failed`, 저장 없음 |
| 권한 | `mb_api` 공용 시세 SELECT만, `mb_ingest` 사용자 표 없음·DELETE 없음, 둘 다 RLS 우회 없음 |
| `/portfolio`·`/history` SQL·RLS | 되돌리는 트랜잭션에서 `mb_api` 역할로 실행(아래) |
| 국내 저장 시세 | 종목이 없어 건너뜀 |

- `/portfolio`·`/history` 결과
  - 컨텍스트가 없으면 0행이다.
  - 시험 자산(미국 주식·ETF)을 AAPL·SPY에 연결할 수 있고, 주식 ↔ ETF 종류 불일치와 USD ↔ KRW 통화 불일치는 거부된다.
  - 최신 자동 시세·이력이 저장값과 같다. USD 환율 이력도 함께 온다.
  - `mb_api`로 시세를 수정하면 42501이다.
  - 시험 자산과 역할 전환은 모두 되돌렸다.
- **앱 계산(실제 AAPL 시세 + 실제 USD 환율, 임시 Dart 시험 2/2, 실행 후 삭제)**
  - 같은 날은 직접 입력이 이기고, 직접 입력이 없으면 Tiingo 최신 값을 쓴다.
  - 원화 평가 = 수량 × 종가 × 그날 환율이다. 과거 날짜는 그날 값만 쓴다.
  - 가격 효과 + 환율 효과 = 원화 평가 손익이고, TWR이 계산된다.

### 기존 데이터 보존(백업과 대조)
- **기존 행이 바뀌거나 사라진 표 없음, 구조 변화 없음.** 계좌 1·자산 1·거래 6·직접 입력 가격 1·사용자·서명 키·환율 765·코인 398이 그대로다.
- 추가(공용 표만): `instrument` 2→4, `instrument_price_daily` 398→900(+502), `ingest_log` 6→9(실제 미국 실행 3건, 모두 `ok`)
- 시험의 모의 실행 기록은 그 시험이 지웠다.

### 정리·보안
- 수집 Worker를 종료했다(8787·8788·5180 대기 0). 실행 중인 수집은 0이다.
- `mb_ingest`·`mb_api` 모두 NOLOGIN·PASSWORD NULL이다. 쓰던 `mb_ingest` 비밀번호로 접속하면 거부된다.
- 삭제한 것: `.dev.vars`(사용자 키 포함), `MB_INGEST_PASSWORD`, 백업, Worker 로그, 시세 내보내기·진단 스크립트. `env/db.dev.env`에는 `DATABASE_URL_DEV`만 있다.
- 비밀값 검사(공급자 키 원문·디코딩·인코딩 형태, 임시 비밀번호, 작업 출력·도구 결과 포함 287개 파일)
  - 삭제 전: `.dev.vars`와 백업만 걸렸다(로그·출력에 키 없음).
  - 삭제 후: 실제 비밀값 0건.
- 회귀: Workers 모의 146/146(타입 검사 통과), 수집 Worker 번들, mb_core 35/35, Flutter analyze 문제 없음·48/48, 웹 release 빌드 성공.
- **배포·Cron·운영은 여전히 비활성이다.**

## 14. 7-3.4c 국내 경로 수정(모의 시험만)

사용자가 활용신청 상세의 요청주소로 상세기능 이름을 확인했다. 실제 호출·DB 접속·키 사용은 하지 않았다.

- **호출 주소(서비스 주소 + 상세기능, 한 번만 잇는다)**
  - 주식: `https://apis.data.go.kr/1160100/GetStockSecuritiesInfoService_V2/getStockPriceInfo_V2`
  - ETF: `https://apis.data.go.kr/1160100/GetSecuritiesProductInfoService_V2/getETFPriceInfo_V2`
  - 이전 값(`getStockPriceInfo`, `getETFPriceInfo`)은 상세기능 이름의 `_V2`가 빠져 있었다(코드 12의 원인으로 추정, 실제 응답으로는 다음 단계에서 확인).
- **요청 파라미터(공식 상세기능 기준 점검)**
  - `serviceKey`(필수), `resultType=json`, `likeSrtnCd`, `beginBasDt`, `endBasDt`, `numOfRows`, `pageNo` — 모두 공식 이름.
  - 공식 설명상 `beginBasDt`는 "크거나 같은"(포함), `endBasDt`는 "작은"(제외)이다. 이전 구현은 `endBasDt=to`라 마지막 날이 빠졌다 → `endBasDt = to 다음 날`로 고쳤다.
  - 공식 페이지에는 응답 항목 필드 이름이 없다. `basDt`·`srtnCd`·`clpr` 매핑은 다음 단계 실제 응답으로 확인한다.
- **오류 분류:** 키 단일 인코딩과 결과 코드 분류(03 자료 없음, 20/30/31/32 인증, 22 한도)는 그대로다. 추가된 것:
  - 코드 12는 `bad_response` / `no_service:12`(서비스 경로 오류)로 구분한다.
  - HTTP 4xx의 XML 본문(`returnReasonCode`)도 읽어 분류한다. 본문은 앞 4KB만 분류에 쓰고 저장·기록하지 않는다.
- **시험:** Workers 164 통과·69 건너뜀(실제 API·DB 시험은 자격 증명이 없어 건너뜀), 타입 검사 통과, 수집 Worker 번들 성공(배포 없이 dry-run).

## 15. 7-3.4d 국내 실제 응답 확인, 7-3.5 국내 DEV 등록·수집(2026-12-02)

### 실제 응답(7-3.4d, DB 없음)
- 주식 `getStockPriceInfo_V2`, ETF `getETFPriceInfo_V2` 모두 HTTP 200, 결과 코드 `00`(`NORMAL SERVICE.`), JSON.
- 항목 필드(모두 문자열)
  - 주식: `basDt, srtnCd, isinCd, itmsNm, mrktCtg, clpr, vs, fltRt, mkp, hipr, lopr, trqu, trPrc, lstgStCnt, mrktTotAmt`
  - ETF: `basDt, srtnCd, isinCd, itmsNm, clpr, vs, fltRt, nav, mkp, hipr, lopr, trqu, trPrc, mrktTotAmt, stLstgCnt, bssIdxIdxNm, bssIdxClpr, nPptTotAmt`
- 날짜 `YYYYMMDD`, 종목코드는 `A` 없는 6자리, 종가 `clpr`는 정수 원(종가 × 상장 수 = `mrktTotAmt`로 확인).
- `endBasDt`는 실제로도 제외 기준이다(그대로 보내면 그날이 빠지고, 다음 날을 보내면 포함).
- 주말만 조회한 결과와 없는 종목 코드의 결과는 같다(`00`, totalCount 0). 응답만으로는 구분되지 않으며, 어댑터는 둘 다 "자료 없음"으로 처리한다(오류 아님).
- 기존 어댑터 매핑 그대로 맞다. 수집 코드는 고치지 않았다.

### 국내 DEV 등록·수집(7-3.5)
- 등록(`mb_ingest`): `KRX:005930`(삼성전자, stock, KRW, datagokr:005930), `KRX:069500`(KODEX 200, etf, KRW, datagokr:069500). 기존 id·기호 충돌 없음.
- 수집: 수집 Worker 로컬 Cron(`0 5 * * TUE-SAT`) 1회 → 실행 기록 #21 `ok` 488행(종목마다 244거래일, 2025-12-02~2026-12-01).
  - 요청 기간 `beginBasDt=20251202`, `endBasDt=20261203`(다음 날 전달), `numOfRows=371`, totalCount 244 → 한 페이지에 다 들어옴(잘림 없음).
- 검증(`test/phase735b-real.test.ts`, 8개 통과)
  - 저장값과 실제 응답 244/244 일치(종목마다), 평일·KRW·양수·중복 없음
  - 실제 재실행(#22 `ok`): 기존 행(값·기준 시각·수집 시각) 그대로, 새 행 없음. 미국·코인 시세 그대로
  - 이상치(1원) 보류, 503 저장 없음
  - 권한 그대로
  - 되돌리는 트랜잭션 안에서 국내 시험 자산 연결 → 실제 최신 시세 반환. 종류·통화가 다른 연결 거부. 같은 날 직접 입력 가격도 함께 내려가고, 앱 병합에서 직접 입력이 이긴다(임시 Dart 확인). 미등록 UID 문맥은 거부(28000)
- 백업 대조: 기존 행 변경 없음, 구조 변화 없음. 추가만: `instrument` 4→6, `instrument_price_daily` 900→1388, `ingest_log` 9→11.
- 실제 사용자 자산에는 자동 연결하지 않았다(앱에서 사용자가 직접 연결).

### 정리
- `mb_ingest`·`mb_api` NOLOGIN·PASSWORD NULL, 쓰던 비밀번호는 거부, 남은 `mb_ingest` 세션 종료.
- `.dev.vars`에는 `DATAGOKR_KEY`만 남김(다음 단계용). `env/db.dev.env`에는 `DATABASE_URL_DEV`만.
- **주의:** 로컬 `wrangler dev`는 나가는 요청 주소를 `workers/.wrangler/state/v3/observability/miniflare-wobs-trace-store`에 기록한다. 공공데이터포털은 키가 주소에 들어가므로 키가 이 파일에 남았다. 이 폴더를 지웠다. 앞으로 로컬 수집 Worker를 쓴 뒤에는 이 폴더를 지우고 비밀값 검사 대상에 넣는다.

## 16. 7-3.5 후속: 실제 외부 시험 실행 보호(2026-12-02, 실제 호출 없음)

- **기본 실행**(`vitest run`, `npm test`):
  - `test/*-real.test.ts`를 포함하지 않는다.
  - 인증키·DB 주소 바인딩은 빈 값으로 덮어쓴다. `.dev.vars`에 키가 있어도 시험 환경에 들어가지 않는다.
  - `test/setup-no-network.ts`가 loopback이 아닌 전역 `fetch`를 모두 막는다.
- **실제 시험 실행**: 명령 앞에 두 값을 직접 지정한다. 둘 다 `process.env`에서만 읽고, `.dev.vars`에서는 읽지 않는다.
  - `MB_REAL_TESTS`: 파일 이름 목록. `all` 같은 전체 선택은 없다.
  - `MB_REAL_CALLS`: 외부 API 호출 수 합.
  ```sh
  MB_REAL_TESTS=phase734d-real MB_REAL_CALLS=6 node node_modules/vitest/vitest.mjs run --reporter=verbose
  ```
  - 합이 다르거나 없으면 시험을 하나도 실행하지 않고, 대상과 호출 수 계획만 보여 주고 멈춘다.
  - 선택하면 그 파일만 포함한다. 그 파일이 필요로 하는 바인딩만 채운다.
- **계획표**: `test/real-plans.ts`. 파일별로 대상, 호출 수, DB 사용, 필요한 값을 적는다.
  - 계획표에 없는 `*-real` 파일이 생기면 설정이 실패한다.
  - 각 파일의 `describe`는 `realOn(env.MB_REAL_TESTS, '<파일 이름>')`이 참일 때만 실행된다. 설정의 파일 제외를 우회해도 이 조건이 막는다.
- **외부 호출 정리**: 기존 모의 시험 `app.test.ts`의 "console 출력에도 토큰·헤더가 없다"는 실제 Google 인증서를 받고 있었다.
  - 이번에 가짜 인증서 응답으로 바꿨다. kid-1이 없어서 401이 나오는 기대값은 같다.
- `test/real-guard.test.ts`(모의 시험 4개)가 기본 실행에서 다음을 확인한다.
  - 바인딩이 빈 값인지
  - 모든 `*-real` 파일이 꺼져 있는지
  - 외부 `fetch`가 막히는지

## 17. 운영(Production) 배포 설계

상태: 설계 확정, 배포 전 코드 반영됨(§17.3 일별 모드, §17.4 대시보드 기준일, §18 PC 스크립트). 운영 자원(DB·Worker·Secret·Cron)은 아직 없다.

### 17.1 환경 분리
| 구분 | DEV | Production |
|---|---|---|
| Neon | 프로젝트 `my-buffett-dev` | 별도 프로젝트 `my-buffett-prod`(Free, 같은 지역·Postgres 버전). CU-시간 한도가 프로젝트별이라 DEV 사용이 운영을 멈추지 않는다 |
| 소유자 연결 | `env/db.dev.env` `DATABASE_URL_DEV` | `env/db.prod.env` `DATABASE_URL_PROD`(사용자가 직접 넣음). PC 도구 전용이며 Worker에는 절대 넣지 않는다 |
| 수집 연결 | 시험 때만 임시 LOGIN | `mb_ingest` LOGIN + 무작위 비밀번호. 주소는 수집 Worker Secret `DATABASE_URL_INGEST`에만 둔다 |
| Worker | 로컬 `wrangler dev`만 | `my-buffett-ingest`(수집), `my-buffett-api`(사용자 API) — 이름·코드·Secret 분리 |
| 공급자 키 | `workers/.dev.vars` | 수집 Worker Secret. DEV와 같은 키를 쓰면 하루 한도를 함께 쓴다(공공데이터포털 사용량 확인 후 결정) |

**Worker 분리**
| | 수집 `my-buffett-ingest` | 사용자 API `my-buffett-api` |
|---|---|---|
| 진입점 | `src/ingest/worker.ts`(scheduled + 관리자 fetch) | `src/index.ts` |
| 공개 주소 | 없음(`workers_dev: false`, `preview_urls: false`, route 없음) | 앱용 주소 필요(API 배포 단계에서 별도 결정) |
| DB 역할 | `mb_ingest`: 공용 표 읽기·쓰기, DELETE 없음, 사용자 표 권한 없음 | `mb_api`: RLS 아래 사용자 표, 공용 표 읽기만 |
| Secret | `DATABASE_URL_INGEST`, `DATAGOKR_KEY`, `TIINGO_KEY`, (`KOREAEXIM_KEY`) | `DATABASE_URL_API`, `ALLOWED_UIDS` |

`ADMIN_TOKEN`은 넣지 않는다. 그러면 관리자 경로는 503 `admin_disabled`로 꺼진다(§17.5).

### 17.2 운영 DB 준비
- 0001~0007 전부 적용해야 한다(운영 프로젝트가 새로 만들어지므로).
  - 절차는 `docs/prod-migration-procedure.md`를 따른다: `status` → 보고서(파일·SHA-256·위험 작업) → 승인 → `migrate --env prod --approve <코드> --backup <...>`.
- 출처(`data_source`)는 0006·0007이 넣는다.
- 마이그레이션에 없는 데이터 작업이 셋 있다. 각각 따로 승인을 받는다.
  1. `roles --env prod --confirm-prod`로 `mb_ingest`를 LOGIN으로 바꾼다. 비밀번호는 `env/db.prod.env`의 `MB_INGEST_PASSWORD`이고, 24자 이상 무작위로 만들며 출력하지 않는다.
  2. 종목을 등록한다(§17.5).
  3. 초기 백필을 실행한다(§17.3).
- `mb_api`는 사용자 API를 배포할 때까지 NOLOGIN으로 둔다.

### 17.3 Cron과 CPU 한도
**일정**(`jobs.ts`가 기준이며 시험으로 확인한다. 요일은 이름으로 적는다):

| 작업 | KST | Cron(UTC) | 휴장·시차 |
|---|---|---|---|
| `fx` | 매일 07:30 | `30 22 * * *`(전날) | ECB가 주말·휴일에 고시하지 않으므로 응답 날짜만 저장한다. 7일 창으로 보충한다 |
| `crypto` | 매일 09:10 | `10 0 * * *` | 일봉이 KST 09:00에 끝나므로 끝난 봉만 저장한다 |
| `kr` | 화~토 14:00 | `0 5 * * TUE-SAT` | 휴장일은 0행이며 정상으로 본다. 10일 창으로 보충한다 |
| `us` | 화~토 08:00 | `0 23 * * MON-FRI` | 23:00 UTC는 19:00 EDT 또는 18:00 EST라서 장 마감(16:00 ET)과 Tiingo 준비(17:30 ET) 뒤다. 휴장일은 행이 없다. 정정 값은 다음 날 10일 창에서 바뀐 종가만 갱신한다 |

- Cloudflare Free의 Cron은 계정당 5개다. 4개를 쓰므로 같은 계정에서는 1개만 남는다.
- 확인 필요: 공공데이터포털 금요일 시세가 토요일 14:00에 나오는가. "다음 영업일 13시 이후"라면 월요일에 나오고, 화요일 실행에서 저장된다(최대 4일 지연). 누락은 생기지 않는다.

**Free 한도(Cron 한 번 기준, Cloudflare 공식 문서)**
- CPU 10ms. 응답 대기(fetch·DB)와 재시도 대기(sleep)는 CPU 시간에 들어가지 않는다.
- 외부 호출 50회.
- 실행 시간 15분.

**작업별 CPU 사용 구간**(코드 기준):

| 구간 | 내용 | 양을 정하는 것 |
|---|---|---|
| 응답 해석 | `JSON.parse` + 행마다 날짜·숫자 검사(`dateText`·`decimalText`)와 주말·완료 판정 | 받은 행 수 × 필드 수(국내 15개, 미국 13개, 코인 13개, 환율 1개) |
| 검증 | `checkQuotes`: 중복 Map, 미래 날짜, 통화, 직전 값 대비 변동 | 행 수 |
| 저장 준비 | `priceRows`/`fxRows`의 `JSON.stringify`. 결합은 DB(`jsonb_to_recordset`)가 한다 | 행 수 |
| DB 호출 | 실행당 5회(잠금, 대상, 직전 값, 저장, 결과). Neon HTTP 드라이버의 요청·응답 처리 | 호출 수(행 수와 거의 무관) |
| 재시도 | 대기는 CPU가 아니다. 다시 받은 응답을 해석하는 몫만 늘어난다 | 실패 횟수 |

**판단**
- 일별 실행: 종목당 수 행(국내·미국 약 7행, 환율 5행, 코인 3행)이라 해석량이 작다. 10ms 안일 가능성이 높지만, 실제 값은 배포 뒤 Cloudflare 지표로 확인해야 한다.
- **백필**: 종목당 200~250행을 해석한다. 일별보다 30배 이상 많고, 종목 수에 비례해 커진다. 10ms를 넘을 위험이 있으므로 Worker에서 하지 않는다.
- 참고(로컬 측정, Cloudflare 수치 아님): 이 PC의 Node에 가짜 응답을 넣고 해석·검증·저장 준비만 쟀다(DB·드라이버·시작 비용 제외).
  - 2~3종목 기준 반복 중앙값: 일별 0.02~0.06ms, 백필 1.0~3.7ms.
  - workerd의 첫 실행(JIT 전)과 드라이버 비용은 이 값에 없다. 비율을 판단하는 데만 쓴다.
- CPU를 넘기면 Cloudflare가 실행을 끊는다. 결과 기록이 없으므로 `ingest_log`가 `running`으로 남는다. 다음 같은 작업이 시작될 때 30분 넘은 기록을 `failed / stale_running`으로 바꾼다. 이 값이 CPU 초과나 비정상 종료의 신호다(§17.4).
- 이 구조는 무료 플랜에서 가능하다. 조건은 백필 분리, 실행당 종목 수 상한, 배포 뒤 CPU 확인이다. 일별 실행이 꾸준히 넘는 것이 확인되면 아래 축소안을 순서대로 적용한다. 그래도 넘으면 무료 Worker로는 불가하다고 판단하고 다시 승인을 받는다. 유료 플랜은 쓰지 않는다.

**일별 모드(수집 Worker) — `run.ts` `mode: 'daily'`, Cron 과 Worker 관리자 경로는 항상 이 모드**

| 규칙 | 내용 |
|---|---|
| 백필 금지 | 저장값이 없는 대상(종목·통화)은 호출하지 않고 `excluded: needs_backfill`로 남긴다. 실행 결과, Worker 로그(`needsBackfill`), `ingest_log.error`에 키가 남는다. 저장값이 있는 대상은 기존대로 최근 창(`windowDays`)만 조회한다 |
| 실행당 대상 10 | `DAILY_MAX_TARGETS = 10`. 넘는 대상은 `excluded: batch_limit`. 작업 네 개 모두 같다 |
| 배치 순환 | `pickBatch`: ① 저장된 최근 날짜가 오래된 대상 먼저 ② 같은 날짜는 id 순서를 날짜(KST)마다 상한만큼 돌린 순서. 처리된 대상은 새 날짜를 받아 뒤로 가고, 실패한 대상은 오래된 채 남아 다시 시도된다. 휴장으로 새 값이 없어도 같은 10개만 뽑히지 않는다. 스키마 변경 없음 |
| 외부 요청 예산 | 실행당 50(`WORKER_SUBREQUEST_LIMIT`) − DB 5(`DB_CALLS_PER_RUN`) = 공급자 45. 대상마다 남은 대상에 최소 1회를 남기고 최대 4회(첫 시도 + 재시도 3)를 준다. 정상은 대상당 1회(10 + DB 5 = 15), 최악은 10 × 4 + 5 = 45. 모자라면 재시도를 줄이고, 그래도 안 되면 `excluded: budget`. 환율 대체(수출입은행)도 같은 예산 안 |
| 결과 기록 | `RunResult`: `eligible`(대상 수), `selected`, `excluded`(키·사유), `deferred`(상한·예산), `apiCalls`(공급자 호출 수). 오류 격리·중복 방지·재시도 규칙은 그대로 |

PC 실행(§18)은 `collect`(최근 창, 백필 없음, 상한·예산 없음)와 `backfill`(저장값 없는 대상만 1년, 코인 200일)이다. 수집 기간(`windowDays` 10일 등)은 바꾸지 않았다.

**축소안**(배포 뒤 Cloudflare 지표로 일별 실행이 10ms를 넘는 것이 확인될 때만 검토):
   - 조회 창 축소(10일 → 5일).
   - 작업을 종목 묶음으로 나눈다. Cron 수 제한 때문에 같은 Cron 안에서 순번(요일·회차)으로 나눠 실행한다.
   - 국내는 응답에서 필요한 필드만 남기도록 해석을 줄인다.

### 17.4 실패 감지
| 방식 | 내용 | 장점 | 단점 |
|---|---|---|---|
| A. 수집 이력 정기 조회 | PC 스크립트가 `ingest_log`와 종목별 최신 시세 날짜를 읽기 전용으로 조회해 요약한다 | 작업 단위 실패(`failed`·`partial`·`stale_running`·`deferred`)를 정확히 본다. 추가 서비스 없음 | 사람이 실행해야 한다. 운영 소유자 연결을 PC에서 쓴다 |
| B. 앱에 상태 표시 | 자산마다 가격 기준일과 "가격 오래됨"을 보여 준다. 기준은 사용자 설정 "가격 유효 일수"다. 성과 화면에 이미 있다 | 사용자가 매일 보는 화면에서 바로 안다. 공용 시세는 `mb_api`가 이미 읽을 수 있어 스키마 변경이 없다 | 작업 실패 사유는 모른다(`ingest_log`는 `mb_api`에 권한이 없음). 사유를 앱에 보이려면 요약 뷰와 마이그레이션(0008)이 필요하다 |
| C. 수동 점검만 | 가끔 앱·DB를 직접 본다 | 구현이 없다 | 늦게 알아챈다. 근거가 남지 않는다 |

**결정: B + A**
- B는 기본 감지다.
  - 대시보드 부제는 "데이터 기준일 YYYY.MM.DD(보유 자산 최신 시세) · 가격 오래됨 n개 · 시세 미확인 n개(평가 제외)"를 보여 준다. 계산은 `mb_core` `priceAsOf`가 한다.
  - 날짜는 보유 자산 평가에 실제로 쓰인 가격의 날짜다(같은 날이면 직접 입력 우선). 미래 날짜는 빼고 따로 센다. 가격이 없으면 날짜를 만들지 않는다.
  - 오래됨 기준은 성과 화면과 같다(`staleDaysForAsset`, 주식 7일·코인 2일).
- A는 주 1회와 B에서 이상을 봤을 때 원인을 확인하는 데 쓴다.
- 작업 실패 사유를 앱에 보이는 0008 요약 뷰는 필요해질 때 따로 제안한다.
- 외부 알림 서비스와 유료 서비스는 쓰지 않는다.

**로그와 민감 정보**
- `observability`는 첫 배포에서 꺼 둔다(지금 설정 유지).
  - 공공데이터포털 키는 요청 주소에 들어간다. Workers Logs나 추적 기능이 나가는 요청 주소를 기록하는지 확인되기 전에는 켜지 않는다.
- Worker 로그(`console.log`)에는 작업, 상태, 개수, 사유 코드만 남긴다. 주소, 키, 응답 원문은 남기지 않는다.
  - `ingest_log.error`도 사유 코드와 종목 키만 담는다(`errorSummary`).
- 실시간 확인이 필요하면 `wrangler tail`을 일시적으로 쓴다(저장되지 않음).
- PC 스크립트도 같은 규칙을 따른다. 주소·키·비밀번호를 출력하지 않고, 출력 파일은 쓰고 나서 지운다.

### 17.5 종목 등록과 관리자 실행
| 방식 | 장점 | 단점 |
|---|---|---|
| **PC 전용 스크립트(채택)** | 공개 주소가 없다. 운영 Worker에 관리자 비밀값이 없다. Node에서 실행하므로 CPU 제한이 없고 `wrangler dev` 추적 저장소(키 기록)도 없다 | PC에 운영 연결정보가 있어야 한다(`env/db.prod.env`, git 제외) |
| 공개 주소 + `ADMIN_TOKEN`만 | 어디서나 호출할 수 있다 | 토큰이 새면 누구나 수집을 실행해 공급자 한도를 쓰고 종목을 바꿀 수 있다. 공개 표면이 늘어난다 |
| 공개 주소 + Cloudflare Access + `ADMIN_TOKEN` | 신원 확인과 토큰의 이중 보호 | 설정이 늘어난다(Zero Trust 구성, 무료 사용 범위·workers.dev 적용 여부 확인 필요). 1인용에는 과하다 |

- **결정:** 수집 Worker에는 공개 주소를 두지 않고 `ADMIN_TOKEN`도 넣지 않는다.
- 종목 등록·수정, 수동 실행, 백필, 상태 조회(§17.4 A)는 PC 스크립트로 한다.
  - 스크립트(§18)는 `registry.ts`의 검증과 SQL, `run.ts`의 `runJob`을 그대로 쓴다.
  - 등록·수집은 `mb_ingest` 연결을 쓴다. 상태 조회는 읽기 전용 트랜잭션을 쓴다.
- 나중에 원격 관리가 필요해지면 Access + `ADMIN_TOKEN` 조합만 검토한다.
- 권한 분리는 그대로다. 사용자 API는 `mb_api`, 수집은 `mb_ingest`이며 서로의 Secret을 갖지 않는다.

### 17.6 운영 배포 순서
각 단계는 앞 단계의 확인 결과를 보고한 뒤 따로 승인을 받는다.

1. 배포 전 코드(§17.3 일별 모드, §17.4 대시보드 기준일, §18 PC 스크립트) — 반영됨, 모의 시험 통과.
2. 사용자 준비: Neon 운영 프로젝트, `env/db.prod.env`, Cloudflare 로그인, Tiingo 키, 공공데이터포털 사용량 확인(§17.7).
3. 운영 DB 상태 조회(읽기) → 마이그레이션 보고서 → 0001~0007 적용(백업 방식 명시).
4. `mb_ingest` 운영 LOGIN과 비밀번호.
5. 운영 종목 등록(목록 승인).
6. 초기 백필(PC, 실제 호출 = 종목 수 + 환율 통화 수) → 저장 결과 확인.
7. 수집 Worker 배포. `triggers.crons`가 함께 등록되므로 Cron 등록 승인을 포함한다.
   - 바로 다음에 Secret을 넣는다(`wrangler secret put`). Secret이 없는 동안 Cron이 돌면 `not_configured`나 `missing_key`로 건너뛰고 DB에 쓰지 않는다.
8. 첫 Cron 실행 확인: `ingest_log`, 저장 행, Cloudflare CPU 지표. 수동 실행은 하지 않는다.
9. (별도 단계) Firebase 운영 프로젝트와 사용자 API Worker 배포. 이것이 있어야 운영 앱에서 시세가 보인다.

### 17.7 준비 체크리스트
| 항목 | 사용자 | Claude Code |
|---|---|---|
| Neon 운영 프로젝트 생성(Free, 카드 없음) | 생성, 플랜 확인 | 절차 안내 |
| DB 연결정보 등록 | `env/db.prod.env`에 직접 입력(채팅에 붙이지 않음) | 형식·대상 확인(값 출력 없이) |
| Cloudflare 로그인 | `wrangler login`(브라우저), Free·카드 없음·기존 Cron 수 확인 | — |
| Tiingo 키 | 준비(Secret 입력 때 직접 입력) | — |
| 공공데이터포털 키 사용량 | 마이페이지에서 일일 트래픽 한도 확인, DEV와 같은 키를 쓸지 결정 | 하루 예상 호출 수 계산 |
| 마이그레이션 승인 | 보고서 확인, 승인 코드, 백업 방식 | 보고서 작성, 적용, 확인 |
| 운영 역할 권한 승인 | 승인 | 비밀번호 생성(출력 없음), `roles --confirm-prod`, 권한 확인 |
| Secret 등록 | 키 값 직접 입력 또는 입력 방식 승인 | 명령 준비, 등록 여부만 확인 |
| 초기 백필 승인 | 종목 목록·호출 수 승인 | PC 스크립트 실행, 결과 확인 |
| Worker 배포 승인 | 승인 | `wrangler deploy -c wrangler.ingest.jsonc` |
| Cron 등록 승인 | 승인(배포와 함께 등록됨) | 등록 확인, 첫 실행 결과 확인 |

### 17.8 비용
목표는 $0이다. 쓰는 것은 Cloudflare Workers Free, Neon Free(프로젝트당 월 100 CU-시간·1GB), 공공데이터포털·Tiingo Starter·Frankfurter·Upbit 무료뿐이다.
- 한도를 넘으면 요금이 아니라 차단된다: Workers 1027 오류, Neon 컴퓨트 중지, 공급자 429나 한도 오류.
- 유료 플랜 전환, 카드 등록, 크레딧 구매는 하지 않는다(`docs/billing-safety.md`).
- Tiingo 무료는 내부·개인 용도이고 재배포가 금지된다. 다른 사람과 앱을 공유하기 전에 다시 검토한다.

## 18. 수집 관리 PC 스크립트

수집 Worker의 관리 기능(종목 등록, 초기 백필, 수동 수집, 상태 점검)을 공개 HTTP 주소나 `ADMIN_TOKEN` 없이 PC에서 실행한다.

- 위치: `workers/scripts/ingest-admin.mjs`(실행기), `workers/scripts/ingest-admin-main.ts`(진입점), `workers/src/admin/cli.ts`(본체).
- Node 22에서 실행한다. 실행기는 esbuild로 본체를 메모리에서 묶어 실행하므로 빌드 파일을 쓰지 않는다.
- wrangler·miniflare를 쓰지 않으므로 로컬 추적 파일(요청 주소 기록)이 생기지 않는다.
- 수집 Worker 번들에는 들어가지 않는다.

### 18.1 명령
| 명령 | 종류 | 내용 | 외부 API 호출 |
|---|---|---|---|
| `status` | 읽기 전용 | 작업별 마지막 실행·마지막 성공, 종목별 최신 가격 기준일(미래 제외)·행 수·상태(정상·오래됨·백필 필요·비활성), 통화별 환율 기준일 | 0 |
| `latest` | 읽기 전용 | 종목별·통화별 최신 가격 기준일만 | 0 |
| `runs [--limit 20]` | 읽기 전용 | 최근 수집 실행 기록(`ingest_log`) | 0 |
| `register --exchange --symbol --name --kind --source [--source-symbol] [--alt 출처=기호]` | 쓰기 | 공용 종목 등록(`registry.ts` 검증·중복 방지 SQL). 미리보기는 검증과 기존 등록 확인만 한다 | 0 |
| `backfill --job kr\|us\|fx\|crypto [--id ...]` | 쓰기 | 저장값이 없는 대상은 `backfillDays`(1년, 코인 200일), 있는 대상은 최근 창 | 대상당 정상 1, 최대 4 |
| `collect --job ... --id ...` | 쓰기 | 지정 대상의 최근 창만. 저장값이 없으면 `needs_backfill`로 제외 | 대상당 정상 1, 최대 4 |

- 쓰기 명령은 기본이 미리보기다. 읽기 전용 연결만 쓰고 공급자를 호출하지 않는다. `--execute`가 있어야 실행한다.
- 출력 항목:
  - 환경(DEV, 또는 `*** PRODUCTION(운영) ***`)
  - 호스트 지문(호스트 자체는 출력하지 않음)
  - 작업, 대상 수, 대상별 계획
  - 예상 외부 API 호출(정상·최대)
  - 키 유무(값은 출력하지 않음)
  - 실행 결과: 상태, 처리 수, 저장 후보 행, 실제 호출 수, 제외·실패 종목과 사유
- 종료 코드: 0은 정상, 1은 실행 실패 또는 일부 실패, 2는 사용법 오류이거나 보호 장치가 거부한 경우.

### 18.2 보호 장치
- **연결:** `--env dev|prod`로 고른 환경의 `DATABASE_URL_INGEST_DEV` 또는 `DATABASE_URL_INGEST_PROD` 환경변수만 쓴다. 기본 환경은 없다.
  - 계정이 `mb_ingest`가 아니면 거부한다. 소유자 주소(`DATABASE_URL_DEV`, `env/db.*.env`)는 읽지 않는다.
  - 두 값이 모두 있는데 호스트가 같으면 거부한다.
- **운영:** `--env prod`는 모든 명령(읽기 포함)에 `--approve-prod`가 있어야 한다. 없으면 DB에 연결하기 전에 멈춘다.
- **읽기·쓰기 분리:** `status`·`latest`·`runs`와 미리보기는 READ ONLY 트랜잭션이다. 쓰기는 `--execute` 때만 별도 연결로 한다.
- **비밀값:**
  - 연결정보와 키(`DATAGOKR_KEY`, `TIINGO_KEY`, `KOREAEXIM_KEY`)는 환경변수로만 받는다.
  - 인자에 주소·계정@호스트·키 이름처럼 보이는 값이 있으면 거부한다. 입력값은 출력하지 않는다.
  - DB·네트워크 오류는 이름과 SQLSTATE만 출력한다(원문에 주소가 섞일 수 있음).
- **수집 경로:** 수집은 Worker와 같은 `runJob`을 쓴다. 실행 기록(`ingest_log`), 실행 잠금, 검증, 중복 방지가 같다.

### 18.3 Windows(PowerShell) 실행 예
연결정보는 화면과 기록에 남지 않게 입력한다. `Read-Host -AsSecureString` 입력은 PSReadLine 기록에 저장되지 않는다.

```powershell
cd C:\src\my_buffet\workers
$env:Path = "C:\src\my_buffet\.tools\node;$env:Path"

# 1) 연결정보(mb_ingest)를 이 창에서만 설정
$s = Read-Host 'DATABASE_URL_INGEST_DEV' -AsSecureString
$env:DATABASE_URL_INGEST_DEV = [Runtime.InteropServices.Marshal]::PtrToStringBSTR([Runtime.InteropServices.Marshal]::SecureStringToBSTR($s))
# 수집 명령에만 필요: 같은 방식으로 $env:DATAGOKR_KEY, $env:TIINGO_KEY

# 2) 읽기 전용 점검
node scripts/ingest-admin.mjs status --env dev
node scripts/ingest-admin.mjs runs --env dev --limit 10

# 3) 종목 등록 → 초기 백필(먼저 미리보기, 확인 후 --execute)
node scripts/ingest-admin.mjs register --env dev --exchange KRX --symbol 000660 --name SK하이닉스 --kind stock --source datagokr
node scripts/ingest-admin.mjs backfill --env dev --job kr --id KRX:000660
node scripts/ingest-admin.mjs backfill --env dev --job kr --id KRX:000660 --execute

# 4) 운영: 모든 명령에 --approve-prod(연결정보는 DATABASE_URL_INGEST_PROD)
node scripts/ingest-admin.mjs status --env prod --approve-prod

# 5) 끝나면 이 창의 값을 지운다
Remove-Item Env:DATABASE_URL_INGEST_DEV, Env:DATABASE_URL_INGEST_PROD, Env:DATAGOKR_KEY, Env:TIINGO_KEY -ErrorAction SilentlyContinue
```

- `mb_ingest`는 평소 NOLOGIN이다. 스크립트를 쓰려면 그 환경에서 승인된 LOGIN이 필요하다.
  - 운영: §17.2. 운영에서 Worker가 쓰는 계정과 같다.
  - DEV: 시험 때만 임시 LOGIN, 끝나면 NOLOGIN·PASSWORD NULL로 되돌린다.
- 실제 호출이 있는 명령(`backfill`·`collect` + `--execute`)은 미리보기의 예상 호출 수를 확인한 뒤 실행한다.

### 18.4 배포 뒤 확인(로컬에서 알 수 없는 것)
- Cloudflare CPU 사용량은 배포 뒤 Cloudflare 대시보드(Workers → `my-buffett-ingest` → 지표)에서 확인한다. 로컬 측정은 Cloudflare 수치가 아니다.
- 첫 배포는 Workers Logs와 Tracing을 끈 채로 한다(`observability.enabled: false`, §17.4).
- 실패 감지는 두 가지다: 앱의 가격 최신성 표시(대시보드 데이터 기준일, 성과 화면 "가격 오래됨")와 이 스크립트의 읽기 전용 `status`·`runs`.
