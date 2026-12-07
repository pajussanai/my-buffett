-- 0001 기본 테이블: 설정·계좌·자산·거래·외부 데이터
-- 설계: docs/design/03-database.md
-- 원칙: 금액은 numeric(부동소수 금지), 외부 데이터는 출처·기준 시각 필수,
--       설정은 덮어쓰지 않고 적용 시작 월로 쌓는다.
-- user_id: Neon Auth를 켠 뒤 0003에서 기본값 auth.user_id()와 RLS를 붙인다.

-- 공통: updated_at 자동 갱신
create function mb_touch_updated_at() returns trigger
language plpgsql as $$
begin
  new.updated_at := now();
  return new;
end $$;

-- ───────────── 설정 ─────────────
create table settings_history (
  id               uuid primary key default gen_random_uuid(),
  user_id          text not null,
  effective_month  date not null check (extract(day from effective_month) = 1),
  monthly_salary   numeric(18, 0) check (monthly_salary >= 0),   -- null = 미설정
  monthly_budget   numeric(18, 0) check (monthly_budget >= 0),   -- null = 미설정
  currency         char(3) not null default 'KRW',
  created_at       timestamptz not null default now(),
  unique (user_id, effective_month)
);
comment on table settings_history is '월급·월 투자 예산 이력. 그 달 값 = effective_month <= 그 달인 가장 최근 행. 행이 없으면 미설정';

-- ───────────── 계좌·자산 ─────────────
create table account (
  id                  uuid primary key default gen_random_uuid(),
  user_id             text not null,
  name                text not null check (length(name) between 1 and 60),
  institution         text not null check (length(institution) between 1 and 60),
  account_type        text not null check (account_type in
                        ('brokerage','isa','pension_savings','irp','bank','crypto_exchange','other')),
  base_currency       char(3) not null default 'KRW',
  fractional_allowed  boolean not null default false,
  is_active           boolean not null default true,
  memo                text,
  created_at          timestamptz not null default now(),
  updated_at          timestamptz not null default now()
);
comment on table account is '계좌. 계좌번호는 저장하지 않는다';
create trigger account_touch before update on account
  for each row execute function mb_touch_updated_at();

create table asset (
  id                   uuid primary key default gen_random_uuid(),
  user_id              text not null,
  name                 text not null check (length(name) between 1 and 100),
  symbol               text,
  exchange             text,
  currency             char(3) not null,
  asset_class          text not null check (asset_class in
                         ('kr_stock','global_stock','kr_etf','global_etf','bond',
                          'cash_equivalent','crypto','other')),
  price_source         text,
  source_symbol        text,
  quantity_decimals    smallint not null default 0 check (quantity_decimals between 0 and 18),
  is_manual_valuation  boolean not null default false,
  meta                 jsonb not null default '{}'::jsonb,
  created_at           timestamptz not null default now(),
  updated_at           timestamptz not null default now(),
  unique nulls not distinct (user_id, exchange, symbol)
);
create trigger asset_touch before update on asset
  for each row execute function mb_touch_updated_at();

-- ───────────── 거래(원본) ─────────────
create table txn (
  id                uuid primary key default gen_random_uuid(),
  user_id           text not null,
  account_id        uuid not null references account(id) on delete restrict,
  asset_id          uuid references asset(id) on delete restrict,
  txn_type          text not null check (txn_type in
                      ('deposit','withdraw','opening_balance','buy','sell','dividend','interest',
                       'fee','tax','fx_exchange','transfer_in','transfer_out','split',
                       'product_open','product_mature')),
  trade_date        date not null,
  settle_date       date,
  quantity          numeric(38, 18) check (quantity is null or quantity > 0),
  price             numeric(38, 18) check (price is null or price >= 0),
  currency          char(3) not null,
  gross_amount      numeric(38, 18),
  fee               numeric(38, 18) not null default 0 check (fee >= 0),
  tax               numeric(38, 18) not null default 0 check (tax >= 0),
  fx_rate           numeric(24, 10) check (fx_rate is null or fx_rate > 0),
  fx_rate_kind      text not null default 'none'
                      check (fx_rate_kind in ('actual','reference_estimate','none')),
  counter_currency  char(3),
  counter_amount    numeric(38, 18) check (counter_amount is null or counter_amount > 0),
  split_ratio       numeric(24, 10) check (split_ratio is null or split_ratio > 0),
  plan_item_id      uuid,           -- 0002에서 plan_item 외래키 연결
  memo              text,
  created_at        timestamptz not null default now(),
  updated_at        timestamptz not null default now(),
  deleted_at        timestamptz,    -- 삭제는 표시만(이력 보존)

  -- 유형별 필수 항목
  constraint txn_trade_fields check (
    txn_type not in ('buy','sell','opening_balance')
    or (asset_id is not null and quantity is not null and price is not null)),
  constraint txn_cash_fields check (
    txn_type not in ('deposit','withdraw','dividend','interest','fee','tax')
    or gross_amount is not null),
  constraint txn_fx_fields check (
    txn_type <> 'fx_exchange'
    or (counter_currency is not null and counter_amount is not null and gross_amount is not null)),
  constraint txn_split_fields check (
    txn_type <> 'split' or (asset_id is not null and split_ratio is not null)),
  -- 외화 거래면 환율 종류가 있어야 한다
  constraint txn_fx_rate check (
    currency = 'KRW' or txn_type = 'split'
    or (fx_rate is not null and fx_rate_kind <> 'none'))
);
create index txn_account_date on txn (account_id, trade_date);
create index txn_asset_date on txn (asset_id, trade_date);
create trigger txn_touch before update on txn
  for each row execute function mb_touch_updated_at();

-- 거래 수정 이력: 바뀌기 전 행을 그대로 남긴다
create table txn_revision (
  id          bigint generated always as identity primary key,
  txn_id      uuid not null references txn(id) on delete cascade,
  user_id     text not null,
  before_row  jsonb not null,
  changed_at  timestamptz not null default now()
);

create function mb_txn_revision() returns trigger
language plpgsql as $$
begin
  insert into txn_revision (txn_id, user_id, before_row)
  values (old.id, old.user_id, to_jsonb(old));
  return new;
end $$;
create trigger txn_keep_revision after update on txn
  for each row execute function mb_txn_revision();

-- ───────────── 외부 데이터 ─────────────
create table data_source (
  id          text primary key,             -- 예: 'krx', 'tiingo'
  name        text not null,
  kind        text not null check (kind in ('price','fx','fundamental','macro','crypto_metric')),
  url         text,
  terms_note  text                          -- 이용 조건(비상업·출처 표시 등)
);
comment on table data_source is '데이터 출처. 실제 연결하는 단계(Phase 5)에서 조건을 확인한 뒤 등록한다';

create table price_daily (
  asset_id    uuid not null references asset(id) on delete cascade,
  price_date  date not null,
  close       numeric(38, 18) not null check (close > 0),
  currency    char(3) not null,
  price_kind  text not null default 'close' check (price_kind in ('close','nav','base_price')),
  source_id   text not null references data_source(id),
  as_of       timestamptz not null,         -- 데이터 기준 시각
  fetched_at  timestamptz not null default now(),
  primary key (asset_id, price_date, source_id)
);

create table fx_daily (
  base        char(3) not null,
  quote       char(3) not null default 'KRW',
  rate_date   date not null,
  rate        numeric(24, 10) not null check (rate > 0),
  source_id   text not null references data_source(id),
  as_of       timestamptz not null,
  fetched_at  timestamptz not null default now(),
  primary key (base, quote, rate_date, source_id)
);

create table manual_valuation (
  asset_id        uuid not null references asset(id) on delete cascade,
  valuation_date  date not null,
  value           numeric(38, 18) not null check (value >= 0),
  currency        char(3) not null,
  note            text,
  primary key (asset_id, valuation_date)
);

create table ingest_log (
  id           bigint generated always as identity primary key,
  job          text not null,
  started_at   timestamptz not null default now(),
  finished_at  timestamptz,
  status       text not null check (status in ('running','ok','partial','failed')),
  rows         integer,
  error        text
);
