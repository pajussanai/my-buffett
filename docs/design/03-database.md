# 03. DB 설계 초안

작성일: 2026-11-25 · 상태: 초안 · 기준: PostgreSQL 문법(다른 DB를 고르면 타입만 바꾼다)

## 1. 원칙

- **거래가 원본이다.** 보유 수량·원가·손익은 저장된 거래로부터 언제든 다시 계산할 수 있어야 한다. 스냅샷·결산 표는 계산 결과를 담아 두는 캐시다.
- 금액은 `numeric`(십진수). `float` 금지.
- 외부 데이터에는 항상 **출처(source)·기준 시각(as_of)·수집 시각(fetched_at)**을 붙인다.
- 설정은 덮어쓰지 않고 **적용 시작 월**과 함께 이력으로 쌓는다(과거 계획·계산이 바뀌지 않게).
- AI 결과는 원문(JSON)과 입력 묶음(근거 목록)을 함께 저장한다(나중에 "왜 이렇게 추천했나"를 재현).
- 사용자 1명이지만 모든 표에 `user_id`를 두고 행 단위 접근 제어(RLS)를 건다. 로그인 없이 읽히는 데이터는 없다.

## 2. 테이블 관계도

```mermaid
erDiagram
  settings_history ||--o{ monthly_plan : "그달 예산"
  target_allocation ||--o{ monthly_plan : "그달 목표"
  account ||--o{ txn : ""
  asset ||--o{ txn : ""
  asset ||--o{ price_daily : ""
  asset ||--o{ watchlist : ""
  data_source ||--o{ price_daily : ""
  data_source ||--o{ fx_daily : ""
  data_source ||--o{ evidence : ""
  account ||--o{ snapshot_position : ""
  asset ||--o{ snapshot_position : ""
  snapshot_daily ||--o{ snapshot_position : ""
  monthly_plan ||--o{ plan_item : ""
  asset ||--o{ plan_item : ""
  analysis_run ||--o{ asset_opinion : ""
  analysis_run ||--o{ evidence : "입력 근거"
  asset_opinion ||--o| plan_item : "근거가 된 의견"
  plan_item ||--o{ txn : "실행 기록"
  asset_opinion ||--o{ opinion_outcome : "사후 평가"
```

## 3. 테이블

### 설정
| 테이블 | 주요 열 | 설명 |
|---|---|---|
| `settings_history` | id, effective_month(YYYY-MM), monthly_salary, monthly_budget, currency, created_at | 월급·예산. 그 달에 적용되는 값 = effective_month ≤ 그 달 중 가장 최근 행. **행이 없으면 "미설정"** |
| `target_allocation` | id, effective_month, asset_class, target_weight, min_weight, max_weight | 자산군별 목표 비중·범위 |
| `risk_policy` | id, effective_month, max_single_asset_weight, max_crypto_weight, min_cash_weight, max_cash_weight, stale_price_days, action_multipliers(jsonb) | 위험 제약·배분 엔진 매개변수(06 문서). 모두 사용자가 승인한 값만 |
| `benchmark` | id, asset_class, asset_id | 자산군별 비교 기준 |

### 계좌·자산
| 테이블 | 주요 열 | 설명 |
|---|---|---|
| `account` | id, name, institution, account_type(일반·ISA·연금저축·IRP·예금·거래소…), base_currency, fractional_allowed, is_active | 계좌번호는 저장하지 않는다(뒷자리 4개만 선택 입력) |
| `asset` | id, name, symbol, exchange, currency, asset_class(8종), price_source_id, source_symbol, quantity_decimals, is_manual_valuation, meta(jsonb: 만기·이율 등) | 종목·상품 마스터 |
| `watchlist` | asset_id, reason, added_at | 신규 편입 후보(이 목록 안에서만 AI가 신규 편입을 제안) |

### 거래(원본)
`txn`
| 열 | 설명 |
|---|---|
| id, account_id, asset_id(현금 거래는 null) | |
| type | DEPOSIT, WITHDRAW, BUY, SELL, DIVIDEND, INTEREST, FEE, TAX, FX_EXCHANGE, TRANSFER_IN, TRANSFER_OUT, OPENING_BALANCE, SPLIT, PRODUCT_OPEN, PRODUCT_MATURE |
| trade_date, settle_date | 체결일·결제일 |
| quantity, price, currency | |
| gross_amount, fee, tax, net_amount | 현지통화 |
| fx_rate, fx_rate_kind | 원화 환산 환율과 종류(실제 체결 / 기준 환율 추정) |
| counter_currency, counter_amount | 환전의 상대 통화·금액 |
| split_ratio | 분할·병합 |
| plan_item_id | 월간 계획에서 실행한 거래면 연결 |
| memo, created_at, updated_at, deleted_at | 삭제는 표시만(이력 보존) |

`txn_revision`: 거래 수정 전 값(jsonb)과 시각 — 수정 이력.

### 외부 데이터
| 테이블 | 주요 열 | 설명 |
|---|---|---|
| `data_source` | id, name, kind(가격·환율·재무·거시·암호화폐 지표), url, terms_note | 출처 목록 |
| `price_daily` | asset_id, date, close, currency, price_kind(종가·기준가·NAV), source_id, as_of, fetched_at | PK(asset_id, date, source_id) |
| `fx_daily` | base, quote, date, rate, source_id, as_of, fetched_at | 원화 기준 환율 |
| `manual_valuation` | asset_id, date, value, note | 시세 없는 상품의 수동 평가 |
| `fundamental` | asset_id, period, metric, value, unit, source_id, as_of | 재무·암호화폐 지표(긴 형식) |
| `macro_series` | series_code, date, value, unit, source_id, as_of | 금리·물가 등 |
| `ingest_log` | job, started_at, finished_at, status, rows, error | 수집 성공·실패 기록(대시보드에 표시) |

### 계산 결과(캐시)
| 테이블 | 주요 열 |
|---|---|
| `snapshot_daily` | date, total_value, cash_value, invested_value, external_flow, net_contribution, engine_version |
| `snapshot_position` | date, account_id, asset_id, quantity, cost_local, cost_krw, value_local, value_krw, price_date, fx_date |
| `monthly_summary` | month, twr, money_pnl, net_flow, realized, unrealized_change, income, fees_taxes, weights(jsonb), engine_version |

### 분석·계획
| 테이블 | 주요 열 | 설명 |
|---|---|---|
| `analysis_run` | id, month, model, prompt_version, input_hash, input_bundle(jsonb), raw_output(jsonb), validation(jsonb), status, cost_tokens, created_at | AI 호출 1회 = 1행. 입력 묶음과 원문 저장 |
| `evidence` | id, run_id, kind, asset_id, key, value, unit, as_of, source_id | AI에 준 근거 한 줄씩(ID로 인용됨) |
| `asset_opinion` | id, run_id, asset_id, action, factor_scores(jsonb), ai_confidence, data_coverage, rationale, risks(jsonb), cited_evidence_ids, price_at_opinion, price_date | 종목별 AI 의견 |
| `monthly_plan` | id, month, budget, status(초안·승인·완료·취소), engine_version, params(jsonb), run_id, cash_reserve, approved_at | 월간 계획 |
| `plan_item` | id, plan_id, asset_id, action, recommended_amount, approved_amount, current_weight, post_weight, recommended_weight, opinion_id, note | 종목별 계획 |
| `opinion_outcome` | opinion_id, horizon(1·3·6·12개월), asset_return, benchmark_return, excess_return, evaluated_at | AI 의견 사후 평가 |

## 4. 무결성 규칙(DB 또는 코드에서 강제)

- `plan_item.approved_amount` 합 ≤ `monthly_plan.budget` (저장 시 검사, 위반이면 저장 거부).
- `txn` 유형별 필수 열(매수·매도는 수량·단가 필수, 환전은 상대 통화 필수 등) — CHECK 제약.
- `monthly_plan.budget`은 그 달 `settings_history`의 예산과 같아야 한다(예산 미설정이면 계획 생성 불가).
- 이미 승인된 계획은 수정 불가(취소 후 새로 만들기).

## 5. 크기 추정

종목 50개 × 10년 × 250일 = 12.5만 행(가격), 거래 수천 행, 스냅샷 수만 행 → **수십 MB 이하**. 어떤 무료 DB의 저장 한도에도 걸리지 않는다.
