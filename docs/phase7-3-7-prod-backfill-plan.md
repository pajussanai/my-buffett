# Phase 7-3.7 운영 종목 등록·초기 백필 실행 계획

작성일: 2026-12-03 · 상태: **실행 완료·검증 PASS(주의 2건)·수집 Worker 배포 완료·Secret 재등록 후 kr Cron 성공(12-04)** — §10 실행 기록, §11 정합성 검증, §12 이상 패턴 조사, §13 Worker 배포, §14 첫 Cron 실패와 복구.
이 문서에는 연결 문자열·비밀번호·키를 적지 않는다.

## 1. 사전 확인 결과(읽기 전용)
- **대상 DB:** 운영 호스트 지문 `f7e64bb4`, 개발 `d57e952c`(서로 다름).
- **`mb_ingest` 접속:** `current_user`·`session_user` 모두 `mb_ingest`, `SELECT 1` 통과(READ ONLY).
- **PC 관리 스크립트 미리보기:** `status`, 등록 6건, 백필 4작업을 실행했다.
  - 모두 READ ONLY 연결이었고 공급자 호출은 없었다.
  - 운영 현재 상태: 종목 0, 환율 0, 실행 기록 0.
  - 등록 6건은 검증을 통과했고, 기존 등록이나 기호 충돌이 없다.
- **`DATABASE_URL_INGEST_PROD` 만들기(§5):** PowerShell 창의 환경변수로만 만들었다. 만든 주소를 같음/다름만 비교했다: 계정 `mb_ingest`, 비밀번호·호스트·DB·질의가 모두 파일 값과 같다. 확인 뒤 변수를 지웠다.

## 2. 등록 예정 종목(개발에서 검증한 것과 같음)
| id | 이름 | 종류 | 통화 | 출처:기호 | 작업 |
|---|---|---|---|---|---|
| `KRX:005930` | 삼성전자 | stock | KRW | datagokr:005930 | kr |
| `KRX:069500` | KODEX 200 | etf | KRW | datagokr:069500 | kr |
| `NASDAQ:AAPL` | Apple Inc. | stock | USD | tiingo:AAPL | us |
| `ARCA:SPY` | SPDR S&P 500 ETF Trust | etf | USD | tiingo:SPY | us |
| `UPBIT:KRW-BTC` | 비트코인 | crypto | KRW | upbit:KRW-BTC | crypto |
| `UPBIT:KRW-ETH` | 이더리움 | crypto | KRW | upbit:KRW-ETH | crypto |

환율(등록 없음): `FX_CURRENCIES` 기본값 USD·JPY·EUR에 종목 통화(USD)를 합친다. 결과는 **EUR·JPY·USD**(Frankfurter)다.

## 3. 백필 기간과 예상 규모
기간은 실행일(KST) 기준이다(`jobs.ts` `backfillDays`). 예상 행 수는 개발 실측(같은 길이의 기간)에서 잡았다.

| 작업 | 공급자·경로 | 기간 | 호출(정상/최대) | 예상 행 | 개발 실측 |
|---|---|---|---|---|---|
| fx | Frankfurter `api.frankfurter.dev/v1/<from>..<to>?base=…&symbols=KRW` | 365일 | 3 / 12 | 약 765(통화당 약 255영업일) | 255 × 3 |
| crypto | Upbit `api.upbit.com/v1/candles/days?market=…&count=200` | **200일**(1회 최대 200봉, 기존 어댑터) | 2 / 8 | 약 398(진행 중인 오늘 봉 제외) | 199 × 2 |
| kr | data.go.kr `GetStockSecuritiesInfoService_V2/getStockPriceInfo_V2`, ETF `GetSecuritiesProductInfoService_V2/getETFPriceInfo_V2` | 365일(`endBasDt`는 다음 날로 보냄) | 2 / 8 | 약 488(종목당 약 244거래일) | 244 × 2 |
| us | Tiingo `api.tiingo.com/tiingo/daily/<기호>/prices?startDate=…`(키는 헤더) | 365일 | 2 / 8 | 약 502(종목당 약 251거래일) | 251 × 2 |
| **합계** | | | **9 / 36** | **약 2,150행** | 2,153 |

- **가상자산 기간:** 기존 정책(약 1년)과 달리 200일이다. 기존 어댑터가 Upbit 1회 호출(최대 200봉)만 쓰기 때문이다. 1년으로 늘리려면 어댑터를 바꿔야 해서 이번 범위에서 제외했다.
- **실행 시각에 따른 마지막 날:**
  - 국내: data.go.kr이 다음 영업일 13시 이후에 제공하므로 13시 전에 실행하면 전 영업일이 빠질 수 있다.
  - 미국: Tiingo는 17:30 ET 뒤에 준비된다.
  - 가상자산: 진행 중인 봉은 저장하지 않는다.
  - 빠진 날은 다음 일별 수집(Worker 배포 후)이나 PC `collect`가 채운다.

## 4. 공급자 제한·조건
| 공급자 | 키 | 호출 제한 | 남은 양 확인 | 이용 조건 |
|---|---|---|---|---|
| data.go.kr | `DATAGOKR_KEY`(이 PC `workers/.dev.vars`에 있음, 스크립트는 환경변수만 읽음) | 개발 계정 API별 하루 1만 회 | API로는 확인할 수 없다. 사용자가 포털 마이페이지 → 활용신청 현황에서 확인 | 공공누리 4유형(출처 표시·비상업·변경 금지), 제3자 재배포 금지 |
| Tiingo | `TIINGO_KEY`(**이 PC에 없음**, 사용자가 창에 직접 입력) | 시간당 50, 하루 1,000, 월 500종목 | 사용자 계정 화면 | 개인·내부 용도, 재배포 금지 |
| Upbit | 없음 | 일봉 그룹 IP당 초당 10회(스크립트가 종목 사이 150ms 쉼) | 응답 헤더 | 두나무 저작권, 개인 조회 용도, 재배포 금지 |
| Frankfurter | 없음 | 공정 사용(수치 비공개) | — | ECB 조건, 상업 이용 포함 무료 |

## 5. PowerShell 준비(창 하나에서만, 끝나면 지움)
```powershell
cd C:\src\my_buffet\workers
$env:Path = "C:\src\my_buffet\.tools\node;$env:Path"

# 1) mb_ingest 주소: env\db.prod.env 의 소유자 주소에서 호스트·DB·sslmode 만 쓰고 계정·비밀번호를 바꿔 이 창에만 둔다(출력 없음, 파일 수정 없음)
$kv = @{}
Get-Content '..\env\db.prod.env' | ForEach-Object { if ($_ -match '^\s*([A-Z_]+)\s*=\s*(.*?)\s*$') { $kv[$matches[1]] = $matches[2].Trim('"', "'") } }
$owner = [Uri]$kv['DATABASE_URL_PROD']
$pw = [Uri]::EscapeDataString($kv['MB_INGEST_PASSWORD'])
$env:DATABASE_URL_INGEST_PROD = "postgresql://mb_ingest:$pw@$($owner.Authority)$($owner.PathAndQuery)"
Remove-Variable kv, owner, pw

# 2) 공급자 키(국내·미국 백필 때만): 입력이 화면과 기록에 남지 않는다
$s = Read-Host 'DATAGOKR_KEY' -AsSecureString
$env:DATAGOKR_KEY = [Runtime.InteropServices.Marshal]::PtrToStringBSTR([Runtime.InteropServices.Marshal]::SecureStringToBSTR($s))
$s = Read-Host 'TIINGO_KEY' -AsSecureString
$env:TIINGO_KEY = [Runtime.InteropServices.Marshal]::PtrToStringBSTR([Runtime.InteropServices.Marshal]::SecureStringToBSTR($s))
Remove-Variable s

# 3) 끝나면
Remove-Item Env:DATABASE_URL_INGEST_PROD, Env:DATAGOKR_KEY, Env:TIINGO_KEY -ErrorAction SilentlyContinue
```
- `DATABASE_URL_INGEST_DEV`는 같은 창에 두지 않는다. 두면 스크립트가 호스트를 비교한다.
- `env/db.prod.env`는 읽기만 한다(소유자 주소를 덮어쓰지 않음).

## 6. 명령(먼저 미리보기 → 확인 → `--execute`)
모든 명령에 `--env prod --approve-prod`가 필요하다. 쓰기는 `--execute`가 있어야만 한다. `--execute`가 없으면 READ ONLY 미리보기다.

```powershell
$P = @('--env', 'prod', '--approve-prod')
# 0) 상태
node scripts/ingest-admin.mjs status @P

# 1) 종목 등록(미리보기 → 실행). 외부 API 호출 0
node scripts/ingest-admin.mjs register @P --exchange KRX --symbol 005930 --name 삼성전자 --kind stock --source datagokr
node scripts/ingest-admin.mjs register @P --exchange KRX --symbol 005930 --name 삼성전자 --kind stock --source datagokr --execute
node scripts/ingest-admin.mjs register @P --exchange KRX --symbol 069500 --name 'KODEX 200' --kind etf --source datagokr --execute
node scripts/ingest-admin.mjs register @P --exchange NASDAQ --symbol AAPL --name 'Apple Inc.' --kind stock --source tiingo --execute
node scripts/ingest-admin.mjs register @P --exchange ARCA --symbol SPY --name 'SPDR S&P 500 ETF Trust' --kind etf --source tiingo --execute
node scripts/ingest-admin.mjs register @P --exchange UPBIT --symbol KRW-BTC --name 비트코인 --kind crypto --source upbit --execute
node scripts/ingest-admin.mjs register @P --exchange UPBIT --symbol KRW-ETH --name 이더리움 --kind crypto --source upbit --execute
# (각 --execute 앞에 같은 명령을 --execute 없이 먼저 실행해 미리보기를 확인한다)

# 2) 백필(작업마다 미리보기 → 실행). 키가 없는 것부터
node scripts/ingest-admin.mjs backfill @P --job fx                 # 미리보기: 3개 · 정상 3회
node scripts/ingest-admin.mjs backfill @P --job fx --execute
node scripts/ingest-admin.mjs backfill @P --job crypto             # 2개 · 정상 2회
node scripts/ingest-admin.mjs backfill @P --job crypto --execute
node scripts/ingest-admin.mjs backfill @P --job kr                 # 2개 · 정상 2회 · DATAGOKR_KEY 있음
node scripts/ingest-admin.mjs backfill @P --job kr --execute
node scripts/ingest-admin.mjs backfill @P --job us                 # 2개 · 정상 2회 · TIINGO_KEY 있음
node scripts/ingest-admin.mjs backfill @P --job us --execute

# 3) 확인
node scripts/ingest-admin.mjs status @P
node scripts/ingest-admin.mjs runs @P --limit 10
```

## 7. 재실행·부분 실패
- **등록:** 이미 있으면 "이미 등록됨"으로 끝나고 변경이 없다. 같은 출처 기호가 있으면 등록하지 않는다(중복 방지 SQL).
- **백필:**
  - 대상마다 따로 호출한다. 성공한 대상의 행만 마지막에 한 트랜잭션으로 저장한다. 실패한 대상은 아무것도 쓰지 않는다.
  - 재실행하면 저장값이 있는 대상은 최근 창(10일)만 받는다. 실패해서 저장값이 없는 대상만 다시 1년을 받는다. 그 대상만 `--id <종목id>`로 다시 실행해도 된다.
  - 같은 날짜·출처는 `on conflict ... where close is distinct from` 이라 값이 같으면 갱신하지 않는다.
- **실행 잠금:** 작업마다 실행 중 기록이 하나뿐이다. 스크립트가 중간에 끊기면 그 작업은 30분 동안 `skipped`가 된다(30분 뒤 자동으로 `failed / stale_running` 정리).
- **혼동 방지:**
  - 운영은 `DATABASE_URL_INGEST_PROD`와 `--approve-prod`가 모두 있어야 한다. 출력 첫 줄은 `*** PRODUCTION(운영) ***`이고 호스트 지문은 `f7e64bb4`다.
  - 계정이 `mb_ingest`가 아니면 거부한다. 개발·운영 호스트가 같아도 거부한다.

## 8. 위험과 중단 조건
| 상황 | 조치 |
|---|---|
| 호스트 지문이 `f7e64bb4`가 아님, 또는 첫 줄이 PRODUCTION이 아님 | 즉시 중단 |
| 등록 결과 "등록 안 됨"(기호 충돌)이나 입력 검증 실패 | 중단하고 보고 |
| 백필 결과가 `failed` 또는 `partial` | 다음 작업으로 넘어가지 않는다. 실패 종목·사유(`auth`·`quota`·`server` 등)를 보고 |
| 실제 호출 수가 미리보기 최대를 넘음, 또는 `quota`·429 | 중단(한도 보호) |
| `suspicious_jump`·`currency_mismatch`·`future_date` 보류 | 저장하지 않은 값이다. 원인을 확인한 뒤 진행 |
| 출력에 주소·키 형식이 보임 | 중단하고 출력 파일 삭제, 키 교체 검토 |
| 백필 뒤 Worker 미배포 | 시세가 다음 날부터 오래됨이 된다. 배포 전까지 PC `collect`로 채울 수 있다 |

- **로그와 키:** 키와 요청 주소는 출력하지 않는다. 스크립트는 Node로 실행되므로 wrangler 추적 파일이 없다. 오류는 이름과 SQLSTATE만 출력한다. `ingest_log`에는 사유 코드와 종목 키만 남는다.

## 9. 승인이 필요한 것
1. 운영 종목 6개 등록(외부 호출 0).
2. 초기 백필 4작업: 외부 호출 정상 9회(최대 36회), 예상 약 2,150행. data.go.kr 2, Tiingo 2, Upbit 2, Frankfurter 3.
3. 키 입력: `DATAGOKR_KEY`(기존 키), `TIINGO_KEY`(사용자 직접 입력). 진행 전에 data.go.kr 남은 호출량과 Tiingo 계정 상태를 사용자가 확인한다.

## 10. 실행 기록(2026-12-03)
| 단계 | 결과 | 외부 호출 | 저장 |
|---|---|---|---|
| 종목 등록 6개(미리보기 → `--execute`, 매번 PRODUCTION·지문 `f7e64bb4` 확인) | 6개 모두 "등록됨" | 0 | `instrument` 6행 |
| fx 백필(실행 #1) | ok, 3/3 | 3(계획 3) | EUR·JPY·USD 각 255행(765), 최신 2026-12-02 |
| crypto 백필(실행 #2) | ok, 2/2 | 2(계획 2) | BTC·ETH 각 199행(398), 최신 2026-12-02 |
| us 백필(실행 #3, 사용자 PowerShell, 10:59 KST) | ok | 2(계획 2) | SPY·AAPL 각 251행(502), 최신 2026-12-02 |
| kr 백필(실행 #4, 사용자 PowerShell, 14:21 KST) | ok | 2(계획 2) | 005930·069500 각 244행(488), 최신 2026-12-02 |

- 실패·`partial`·보류 없음. 출력에 비밀번호·주소·키 형식 없음(검사 후 읽음).
- `DATABASE_URL_INGEST_PROD`는 단계마다 별도 PowerShell 프로세스에만 두고 끝에서 지웠다.
- **국내 실행 시각:** data.go.kr은 전 영업일 시세를 13:00 KST 이후에 제공한다. 그 전에 실행하면 마지막 날(12-02)이 빠질 수 있다(다음 수집이나 `collect`가 채움).

## 11. 정합성 검증(Phase 7-3.8, 2026-12-03 14:24 KST, 읽기 전용)
- **연결:** `mb_ingest`, READ ONLY 트랜잭션, SELECT만. 운영 지문 `f7e64bb4`. 개발(`d57e952c`)은 소유자 READ ONLY로 비교만 했다. 외부 API 호출 0, 쓰기 0.
- **건수:** fx 765 · crypto 398 · us 502 · kr 488 = **2,153**(예상과 같음). `instrument` 6, `ingest_log` 4, 고아 시세 0.

| 종목 | 행 | 기간 | 통화·출처 불일치 | 중복 날짜 | NULL·0 이하 | 미래 날짜·as_of | 주말 행 | 평일 빈 날(휴장일) |
|---|---|---|---|---|---|---|---|---|
| KRX:005930 | 244 | 2025-12-03 ~ 2026-12-02 | 0 | 0 | 0 | 0 | 0 | 17(국내 공휴일·연말 휴장) |
| KRX:069500 | 244 | 2025-12-03 ~ 2026-12-02 | 0 | 0 | 0 | 0 | 0 | 17(같은 날들) |
| NASDAQ:AAPL | 251 | 2025-12-03 ~ 2026-12-02 | 0 | 0 | 0 | 0 | 0 | 10(NYSE 휴장일) |
| ARCA:SPY | 251 | 2025-12-03 ~ 2026-12-02 | 0 | 0 | 0 | 0 | 0 | 10(같은 날들) |
| UPBIT:KRW-BTC | 199 | 2026-05-18 ~ 2026-12-02 | 0 | 0 | 0 | 0 | — | 0(매일 연속) |
| UPBIT:KRW-ETH | 199 | 2026-05-18 ~ 2026-12-02 | 0 | 0 | 0 | 0 | — | 0(매일 연속) |

| 환율(→KRW, frankfurter) | 행 | 기간 | 범위(최소~최대) | 중복·0 이하·미래·주말 | 빈 평일 |
|---|---|---|---|---|---|
| EUR | 255 | 2025-12-03 ~ 2026-12-02 | 1,441.01 ~ 1,793.64 | 0 | 6(ECB 휴일) |
| JPY | 255 | 같음 | 8.2264 ~ 9.6391(1엔당) | 0 | 6 |
| USD | 255 | 같음 | 1,324.45 ~ 1,558.09 | 0 | 6 |

- 환율 방향: `base`=외화, `quote`=KRW, `rate`=외화 1단위의 원화 값(설계와 같음). 세 통화의 날짜 집합이 같다(255일, 일부만 있는 날 0). 하루 5% 넘는 변동 0.
- **수집 이력:** #1 fx · #2 crypto · #3 us · #4 kr 모두 `ok`, 오류 없음, `running` 없음, 작업별 1회(중복 실행 없음).
- **권한:** `mb_ingest` LOGIN, 슈퍼유저·역할 생성·DB 생성·RLS 우회 없음. 공유 5개 표에만 SELECT·INSERT·UPDATE(DELETE·TRUNCATE 없음), 나머지 표와 `schema_migrations` 권한 없음(조회 시 42501 확인), `public` 스키마 CREATE 없음, 시퀀스는 `ingest_log_id_seq` USAGE만. `mb_api` NOLOGIN(비밀번호 없음). RLS 20표·정책 80개 유지.
- **개발 DB:** 마지막 변경이 2026-12-02(시세·환율·실행 기록·종목 모두). 이번 작업 중 변경 없음.
- **비밀값:** 모든 출력 파일을 비밀번호·호스트·주소 형식으로 검사했다(없음).

### 주의(수정하지 않음, 관찰만)
1. **KRX 7/31 급등:** 005930 +26.8%(207,000 → 262,500), 069500 +24.2%(87,635 → 108,820). 7/28~7/30에 크게 내린 뒤 회복한 모양이다. 개발(12-02 별도 수집)의 값과 같아 공급자 데이터와는 일치한다. 실제 시세인지는 외부 확인이 필요하다(이번 단계는 API 호출 금지). 검증 기준(주식·ETF 35%)보다 작고, 백필은 저장값이 없을 때라 급등 검사를 거치지 않는다.
2. **ETH 같은 종가 3일:** 2026-08-13~15 종가 2,662,000. 개발 값과 같다. Upbit 원자료와 대조가 필요하다면 별도 승인을 받아 확인한다.
- 005930의 같은 종가 연속 5회는 호가 단위상 흔한 일이라 문제로 보지 않는다.
- 개발과 운영의 종목별 해시가 다른 것은 백필 기간이 하루 다르기 때문이다(개발 12-02, 운영 12-03 실행).

## 12. 가격 이상 패턴 원인 조사(Phase 7-3.9, 2026-12-03, 코드·문서·READ ONLY 조회만)
### KRX 7/31 급등 — 판정: **추가 원천 데이터 확인 필요**(어댑터 처리 오류 가능성은 낮음)
- **매핑:** `parseDatagokr`는 `clpr`(종가, 정수 원, 수정 전) 하나만 쓴다. `vs`(전일 대비)·`fltRt`(등락률)·`nav`·`mkp/hipr/lopr`는 쓰지 않는다. 단위 변환·수정주가 계산·보간·정렬 없음. `decimalText`는 쉼표·앞자리 0만 정리한다. `clpr`가 종가 원 단위인 것은 7-3.4d에서 `종가 × 상장 수 = mrktTotAmt`로 확인했다(설계 §15).
- **저장 경로:** 7-3.5 실측 시험(`phase735b-real.test.ts`)에서 DEV 저장값과 같은 날의 실제 응답이 종목마다 244/244 일치했다(7/31 포함 기간). 운영(12-03)과 개발(12-02)은 서로 다른 날 따로 받았는데 7/28~8/3 값이 모두 같다.
- **공통 로직 가능성:** 두 종목은 서로 다른 서비스(주식·증권상품)에서 따로 호출하고, 종목코드가 정확히 같은 행만 쓴다. 두 시계열을 섞거나 비율을 바꾸는 공통 처리는 없다. `069500/005930` 비율이 7/20~8/10 내내 0.41~0.43으로 안정적이다(두 시계열이 같이 움직임). 휴장일 빈 날이 실제 휴장일과 정확히 맞아 날짜 밀림도 없다.
- **판단하지 못한 것:** 실제 시장이 그렇게 움직였는지는 저장 자료만으로는 알 수 없다. 2026년 국내 두 종목은 ±8% 넘는 날이 39번 있는 고변동 구간이고, 7/31은 그중 가장 크다. 같은 날 미국·코인·환율에는 이에 맞먹는 움직임이 없다(USD/KRW +0.69%).

### ETH 8/13~15 같은 종가 — 판정: **원천 데이터 특성으로 설명 가능**(어댑터가 만들 수 없음), 최종 확인은 원천 대조
- **매핑:** `parseUpbitDays`는 봉 하나 → 행 하나다. 날짜는 `candle_date_time_kst`의 날짜(KST 09:00 시작 봉), 종가는 `trade_price`(소수 8자리까지, 정수 원 값은 그대로)이고, 저장은 `numeric(38,18)`이라 반올림으로 다른 값이 같아질 수 없다. 빈 날을 앞 값으로 채우는 코드가 없고, 같은 묶음 안 중복은 같은 날짜끼리만 합친다. 세 행의 `as_of`가 날마다 다르다(서로 다른 봉).
- **주변 자료:** 앞뒤 ETH 변동이 +0.08%·+0.34%·−0.11%로 아주 작고, BTC도 같은 기간 −0.48~+0.14%로 조용하다. 개발 값과 같다.
- 시가·고가·저가·거래량을 저장하지 않아서, 체결이 정말 같은 가격에서 끝났는지는 원천 봉으로만 확인할 수 있다.

### 결론
- 데이터 수정·재수집은 **지금 필요 없다**. 두 패턴 모두 코드가 만든 흔적이 없고, 재수집해도 같은 원천에서 같은 값을 받을 가능성이 높다.
- 확인하려면 별도 승인 뒤 읽기 전용 대조를 한다(DB 쓰기 없음):
  1. data.go.kr 주식·ETF 각 1회(2026-07-27~08-03): `clpr`, `vs`, `fltRt`, `mkp/hipr/lopr`, `trqu`. ETF는 `nav`, `bssIdxClpr`(코스피200 지수 종가)로 지수 자체가 움직였는지 확인한다. 저장값과 같은지도 대조한다.
  2. Upbit 일봉 1회(`to=2026-08-16T00:00:00Z`, `count=5`): 8/13~15 `opening/high/low/trade_price`, `candle_acc_trade_volume`.
  3. 가능하면 KRX 정보데이터시스템 화면(사용자 직접)에서 7/31 종가를 본다.
- 원천과 다르면: 정정 방법(해당 날짜만 수정 또는 재수집)을 계획하고 승인을 받는다. 정정 전후 건수·값·실행 기록을 대조한다.
- 개선 후보(이번에 고치지 않음): 백필은 저장된 앞 값이 없어 급등 검사(`validate.ts`)를 거치지 않는다. 묶음 안 연속 값끼리 비교하는 검사를 넣을지 다음 단계에서 정한다.

## 13. 수집 Worker 운영 배포(Phase 7-3.6g, 2026-12-03)
- **계정:** Cloudflare 1개, 유료 구독 0(Free). 배포 전 Worker 0·Cron 0·Zone 0. 업그레이드·결제 수단 요구 없음.
- **배포:** `wrangler deploy -c wrangler.ingest.jsonc`(wrangler 4.168.0). 66 KiB(gzip), 시작 10ms. 버전: `090f6f30`(배포 15:11 KST) → Secret 등록마다 새 버전 → 현재 `666d2161`(15:14 KST, 100%).
- **배포 전 확인:** 타입 검사 통과, 모의 시험 176개 통과(실제 API·DB 시험 건너뜀), `--dry-run` 빌드, 번들에 비밀값·주소 없음.
- **Cron(UTC → KST):** `30 22 * * *` fx 매일 07:30 · `10 0 * * *` crypto 매일 09:10 · `0 5 * * TUE-SAT` kr 화~토 14:00 · `0 23 * * MON-FRI` us 화~토 08:00. 계정 전체 Cron 4(Free 한도 5).
- **Secret(이름만):** `DATABASE_URL_INGEST`(`mb_ingest` 주소, 소유자 주소 아님), `DATAGOKR_KEY`, `TIINGO_KEY`. 값은 표준 입력·숨김 입력으로만 넣었고 출력·파일에 남기지 않았다. `ADMIN_TOKEN`은 등록하지 않음 → 관리자 경로는 꺼진 상태. `KOREAEXIM_KEY`(선택)도 없음. 일반 변수는 `FX_CURRENCIES=USD,JPY,EUR`뿐.
- **공개 접근:** workers.dev `enabled:false`, preview `false`, route 0, custom domain 0. HTTP 처리기(`/health`, `/admin/*`)는 코드에 있지만 닿는 주소가 없다. 첫 Worker 생성 때 계정 workers.dev 하위 도메인이 자동으로 생겼으나 이 Worker는 꺼져 있다.
- **로그:** observability 없음(Logs·Tracing 꺼짐), logpush `false`, tail consumer 없음.
- **DB:** 운영(`f7e64bb4`) 마지막 쓰기 14:21 KST(kr 백필 #4)·실행 4건 그대로. 개발(`d57e952c`) 마지막 쓰기 12-02 그대로. 둘 다 READ ONLY로 확인했다. 수동 실행·Cron 강제 실행·외부 API 호출 없음.
- **다음 정규 실행(KST):** 12-04(금) 07:30 fx → 08:00 us → 09:10 crypto → 14:00 kr.
- **무료 한도(추정, 실측 전):** 하루 최대 4회 실행, 실행당 외부 요청 최대 50(DB 약 5 포함), CPU는 네트워크 대기를 빼고 작은 JSON 해석뿐이라 10ms 안으로 예상. 로그가 꺼져 있어 CPU 실측 대신 `ingest_log` 완료 여부로 판단한다(CPU 초과로 끊기면 `running`이 남고 30분 뒤 `failed / stale_running`으로 바뀐다).

## 14. 첫 정규 Cron 결과(2026-12-04 09:34 KST 확인) — **FAIL: 수집 0건, 데이터 손상 없음**
- **실행 기록(`ingest_log`, READ ONLY):** 오늘 기록 0건. 백필 4건(#1~#4)만 있다. `running` 0. 배포 뒤 바뀐 시세·환율 행 0, 중복 0, 미래·주말·0 이하 0. 최신일은 모두 2026-12-02 그대로다.
- **Cloudflare Cron 분석(GraphQL `workersInvocationsScheduled`, 읽기 전용):** 세 Cron이 제시간에 실행됐다. 모두 `scriptThrewException`, subrequest 0, CPU 1.2~1.8ms.

  | 작업 | 예정(KST) | 실행(UTC) | 결과 | 외부·DB 요청 |
  |---|---|---|---|---|
  | fx | 07:30 | 12-03 22:30:28 | 예외 | 0 |
  | us | 08:00 | 12-03 23:00:47 | 예외 | 0 |
  | crypto | 09:10 | 12-04 00:10:02 | 예외 | 0 |

- **원인(재현으로 확인):** 7-3.6g에서 `DATABASE_URL_INGEST`·`DATAGOKR_KEY`를 PowerShell 5.1 파이프로 `wrangler secret put`에 넣었다. 이 환경의 파이프는 값 앞에 UTF-8 BOM(`EF BB BF`)을 붙인다(더미 문자열로 확인. `$OutputEncoding`을 바꿔도 같음). wrangler는 뒤 공백만 지운다. 앞에 BOM이 붙은 주소는 neon 드라이버가 첫 질의 때 네트워크 전에 "not a valid URL"로 실패한다(네트워크를 막고 더미 주소로 재현). 그래서 `startRun` 전에 예외가 나고 실행 기록이 남지 않았다. Cloudflare 기록(예외·subrequest 0)과 같다. `TIINGO_KEY`는 사용자가 숨김 입력으로 넣어 해당 없음.
- **영향:** 12-03 시세·환율이 아직 없다. 외부 API 호출 0, DB 쓰기 0, 기존 데이터 변경 없음. 같은 Secret을 쓰는 kr(14:00)도 수정 전에는 같은 방식으로 실패한다(쓰기 없음). 고친 뒤 첫 실행이 평소 조회 범위(fx 7일, crypto 3일, kr·us 10일)로 빠진 날을 채운다. crypto는 12-06 09:10 실행 전까지 고쳐야 12-03 봉이 범위 안에 든다.
- **수정안(별도 승인 필요, 운영 Secret 변경):** `reput-secrets.mjs`로 두 Secret을 다시 넣는다. Node가 wrangler 표준 입력에 바이트를 직접 쓴다(파이프 없음). 등록 전 점검으로 계정 `mb_ingest`·지문 `f7e64bb4`·BOM·공백 없음·ASCII를 확인한다(점검만 해 봄: 통과). 확인은 다음 정규 Cron(`ingest_log`·Cron 분석)으로 한다. 수동 실행은 하지 않는다.
- **재발 방지 후보(코드 변경·재배포 승인 필요):** `depsFromEnv`에서 Secret 앞뒤 BOM·공백 제거. 배포 절차에서 PowerShell 파이프 대신 숨김 입력이나 Node 직접 입력을 쓴다.

### Secret 재등록(2026-12-04 09:45 KST, 승인됨)
- `reput-secrets.mjs --check` → `--execute`. 대상은 `wrangler.ingest.jsonc`(`my-buffett-ingest`)의 `DATABASE_URL_INGEST`·`DATAGOKR_KEY`뿐이다. `TIINGO_KEY`는 바꾸지 않았다.
- 점검: 계정 `mb_ingest`, 지문 `f7e64bb4`, 비밀번호 일치, BOM·앞뒤 공백 없음, ASCII. Node가 wrangler 표준 입력에 바이트를 직접 썼다(PowerShell 파이프 없음).
- 결과: 두 Secret 등록 성공(종료 코드 0). 출력에 비밀값 없음.
- `wrangler secret list`: `DATABASE_URL_INGEST`·`DATAGOKR_KEY`·`TIINGO_KEY`. 새 버전 `69ecd755`, `99088868`(Secret 등록으로 생긴 버전, 코드 재배포 아님). Cron 4·workers.dev·preview 꺼짐·route 0 그대로.
- DB 접속·수동 실행·외부 API 호출 없음. 확인은 14:00 KST kr 정규 Cron으로 한다.

### Secret 재등록 후 첫 실행 확인(2026-12-04 14:07 KST, 읽기 전용)
확인 방법: `mb_ingest` READ ONLY 트랜잭션(SELECT만, 지문 `f7e64bb4`), Cloudflare GraphQL 조회(GET 성격). 수동 실행·외부 API 호출·DB 변경 없음.

| 항목 | 결과 |
|---|---|
| Cloudflare 실행 | `0 5 * * TUE-SAT` 2026-12-04 05:00:32 UTC(14:00 KST) **success**, 하위 요청 7, CPU 13.8ms |
| `ingest_log` | id 5 `kr` **ok**, rows 16, 14:01:10~14:01:11 KST(0.90초), 오류 없음, `running` 0 |
| 새로 쓴 행 | `KRX:005930` 2026-12-03 = 201,000, `KRX:069500` 2026-12-03 = 86,900(전일 대비 +2.81%, +3.29%, 한도 35% 안) |
| 기존 값 정정 | 0(받은 16개 중 나머지는 저장 값과 같아 바뀌지 않음) |
| 정합성 | 중복 0, 미래 날짜 0, 주말 0, 0 이하 0. 합계 시세 1,390·환율 765·종목 6 |
| 12-04 국내 시세 | 아직 없음(정상: 공공데이터포털은 다음 영업일 13시 이후 제공 → 12-05 실행에서 수집) |

결론: Secret 재등록으로 BOM 문제가 해결됐다. DB 접속·`DATAGOKR_KEY` 모두 정상이다.

남은 확인과 주의:
- fx(12-05 07:30), us(12-05 08:00), crypto(12-05 09:10) 다음 정규 실행에서 회복 여부를 확인한다. 세 작업이 쓰는 Secret 중 `TIINGO_KEY`는 재등록하지 않았지만, 실패 원인은 DB 주소였으므로 같은 방식으로 회복될 것으로 본다(확인 전).
- CPU 13.8ms는 Free 플랜 Cron 기준 10ms를 넘었지만 실행은 성공했다. 반복되면 실패할 수 있으므로 다음 실행들의 CPU를 계속 본다.
- 재확인(2026-12-04 18:06 KST, 읽기 전용): 위 결과 그대로. 오늘 실행 기록은 id 5 kr ok 1건뿐. 추가 점검 NULL 가격·NULL/0 이하 환율·미래 날짜 환율 모두 0. KRX 두 종목 각 245건, 최신 12-03. 배포 버전 `99088868`(100%), Secret 이름 3개(`DATABASE_URL_INGEST`·`DATAGOKR_KEY`·`TIINGO_KEY`), Cron 4·공개 접근 꺼짐·유료 구독 0 그대로.
