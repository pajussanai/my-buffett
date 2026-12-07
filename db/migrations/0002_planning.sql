-- 0002 계획·분석·계산 결과 테이블
-- 설계: docs/design/03-database.md, 06-ai-and-allocation.md

-- ───────────── 목표·제약(사용자가 승인한 값만) ─────────────
create table target_allocation (
  id               uuid primary key default gen_random_uuid(),
  user_id          text not null,
  effective_month  date not null check (extract(day from effective_month) = 1),
  asset_class      text not null check (asset_class in
                     ('kr_stock','global_stock','kr_etf','global_etf','bond',
                      'cash_equivalent','crypto','other')),
  target_weight    numeric(7, 6) not null check (target_weight between 0 and 1),
  min_weight       numeric(7, 6) check (min_weight between 0 and 1),
  max_weight       numeric(7, 6) check (max_weight between 0 and 1),
  unique (user_id, effective_month, asset_class),
  check (min_weight is null or min_weight <= target_weight),
  check (max_weight is null or max_weight >= target_weight)
);

create table risk_policy (
  id                        uuid primary key default gen_random_uuid(),
  user_id                   text not null,
  effective_month           date not null check (extract(day from effective_month) = 1),
  max_single_asset_weight   numeric(7, 6) check (max_single_asset_weight between 0 and 1),
  max_crypto_weight         numeric(7, 6) check (max_crypto_weight between 0 and 1),
  min_cash_weight           numeric(7, 6) check (min_cash_weight between 0 and 1),
  max_cash_weight           numeric(7, 6) check (max_cash_weight between 0 and 1),
  stale_price_days          smallint check (stale_price_days > 0),
  action_multipliers        jsonb,        -- 배분 엔진 가중치(사용자 승인값)
  cash_ratio_by_stance      jsonb,        -- 시장 판단별 현금 유보 비율(사용자 승인값)
  unique (user_id, effective_month)
);

create table benchmark (
  user_id      text not null,
  asset_class  text not null,
  asset_id     uuid not null references asset(id) on delete cascade,
  primary key (user_id, asset_class)
);

create table watchlist (
  user_id   text not null,
  asset_id  uuid not null references asset(id) on delete cascade,
  reason    text,
  added_at  timestamptz not null default now(),
  primary key (user_id, asset_id)
);
comment on table watchlist is '신규 편입 후보. AI는 이 목록 안에서만 신규 편입을 제안한다';

-- ───────────── AI 분석 기록 ─────────────
create table analysis_run (
  id              uuid primary key default gen_random_uuid(),
  user_id         text not null,
  plan_month      date not null check (extract(day from plan_month) = 1),
  runner          text not null check (runner in ('claude_code','api','none')),
  model           text,
  prompt_version  text not null,
  input_hash      text not null,
  input_bundle    jsonb not null,
  raw_output      jsonb,
  validation      jsonb,
  status          text not null check (status in ('requested','running','validated','rejected','failed')),
  created_at      timestamptz not null default now()
);

create table evidence (
  id          text not null,          -- 근거 ID(예: E301), 실행 안에서 유일
  run_id      uuid not null references analysis_run(id) on delete cascade,
  kind        text not null,
  asset_id    uuid references asset(id) on delete set null,
  key         text not null,
  value       text not null,
  unit        text,
  as_of       date not null,
  source_id   text not null references data_source(id),
  primary key (run_id, id)
);

create table asset_opinion (
  id                  uuid primary key default gen_random_uuid(),
  run_id              uuid not null references analysis_run(id) on delete cascade,
  asset_id            uuid not null references asset(id) on delete cascade,
  action              text not null check (action in ('increase','maintain','reduce','hold_off','new_entry')),
  factor_scores       jsonb not null,       -- 1~5 또는 null(데이터 부족)
  ai_confidence       text check (ai_confidence in ('high','medium','low')),
  data_coverage       numeric(5, 4) not null check (data_coverage between 0 and 1),  -- 코드가 계산
  rationale           text not null,
  risks               jsonb not null default '[]'::jsonb,
  cited_evidence_ids  text[] not null default '{}',
  price_at_opinion    numeric(38, 18),
  price_date          date
);

create table opinion_outcome (
  opinion_id        uuid not null references asset_opinion(id) on delete cascade,
  horizon_months    smallint not null check (horizon_months in (1, 3, 6, 12)),
  asset_return      numeric(18, 10),
  benchmark_return  numeric(18, 10),
  excess_return     numeric(18, 10),
  evaluated_at      timestamptz not null default now(),
  primary key (opinion_id, horizon_months)
);

-- ───────────── 월간 계획 ─────────────
create table monthly_plan (
  id              uuid primary key default gen_random_uuid(),
  user_id         text not null,
  plan_month      date not null check (extract(day from plan_month) = 1),
  budget          numeric(18, 0) not null check (budget >= 0),
  status          text not null default 'draft' check (status in ('draft','approved','done','cancelled')),
  method          text not null check (method in ('rules','ai')),
  engine_version  text not null,
  params          jsonb not null default '{}'::jsonb,
  run_id          uuid references analysis_run(id) on delete set null,
  cash_reserve    numeric(18, 0) not null default 0 check (cash_reserve >= 0),
  created_at      timestamptz not null default now(),
  approved_at     timestamptz,
  check (status <> 'approved' or approved_at is not null)
);
-- 한 달에 살아 있는(취소 안 된) 계획은 하나
create unique index monthly_plan_one_active
  on monthly_plan (user_id, plan_month) where status <> 'cancelled';

create table plan_item (
  id                  uuid primary key default gen_random_uuid(),
  plan_id             uuid not null references monthly_plan(id) on delete cascade,
  asset_id            uuid not null references asset(id) on delete restrict,
  action              text not null check (action in ('increase','maintain','reduce','hold_off','new_entry')),
  recommended_amount  numeric(18, 0) not null check (recommended_amount >= 0),
  approved_amount     numeric(18, 0) check (approved_amount >= 0),
  current_weight      numeric(7, 6),
  post_weight         numeric(7, 6),
  recommended_weight  numeric(7, 6),
  opinion_id          uuid references asset_opinion(id) on delete set null,
  note                text,
  unique (plan_id, asset_id)
);

alter table txn add constraint txn_plan_item_fk
  foreign key (plan_item_id) references plan_item(id) on delete set null;

-- 계획 합계 ≤ 예산(앱·엔진이 먼저 지키고, DB가 마지막으로 한 번 더 막는다)
create function mb_check_plan_budget() returns trigger
language plpgsql as $$
declare
  v_plan uuid := coalesce(new.plan_id, old.plan_id);
  v_budget numeric;
  v_rec numeric;
  v_app numeric;
begin
  select budget into v_budget from monthly_plan where id = v_plan;
  select coalesce(sum(recommended_amount), 0), coalesce(sum(coalesce(approved_amount, 0)), 0)
    into v_rec, v_app from plan_item where plan_id = v_plan;
  if v_rec > v_budget or v_app > v_budget then
    raise exception '계획 합계가 월 예산을 넘습니다 (예산 %, 추천 합계 %, 승인 합계 %)', v_budget, v_rec, v_app
      using errcode = 'check_violation';
  end if;
  return null;
end $$;
create constraint trigger plan_item_budget
  after insert or update on plan_item
  deferrable initially deferred
  for each row execute function mb_check_plan_budget();

-- 승인된 계획은 고칠 수 없다(취소 후 새로 만들기)
create function mb_lock_approved_plan() returns trigger
language plpgsql as $$
declare
  v_status text;
begin
  select status into v_status from monthly_plan where id = coalesce(new.plan_id, old.plan_id);
  if v_status in ('approved','done') then
    raise exception '승인된 계획의 항목은 수정할 수 없습니다' using errcode = 'check_violation';
  end if;
  return coalesce(new, old);
end $$;
create trigger plan_item_lock before insert or update or delete on plan_item
  for each row execute function mb_lock_approved_plan();

-- ───────────── 계산 결과(캐시, 거래로부터 다시 만들 수 있음) ─────────────
create table snapshot_daily (
  user_id           text not null,
  snap_date         date not null,
  total_value       numeric(24, 4) not null,
  cash_value        numeric(24, 4) not null,
  invested_value    numeric(24, 4) not null,
  external_flow     numeric(24, 4) not null,
  net_contribution  numeric(24, 4) not null,
  engine_version    text not null,
  computed_at       timestamptz not null default now(),
  primary key (user_id, snap_date)
);

create table snapshot_position (
  user_id      text not null,
  snap_date    date not null,
  account_id   uuid not null references account(id) on delete cascade,
  asset_id     uuid not null references asset(id) on delete cascade,
  quantity     numeric(38, 18) not null,
  cost_local   numeric(38, 18) not null,
  cost_krw     numeric(24, 4) not null,
  value_local  numeric(38, 18),
  value_krw    numeric(24, 4),
  price_date   date,
  fx_date      date,
  primary key (user_id, snap_date, account_id, asset_id)
);

create table monthly_summary (
  user_id            text not null,
  month              date not null check (extract(day from month) = 1),
  twr                numeric(18, 10),
  money_pnl          numeric(24, 4),
  net_flow           numeric(24, 4),
  realized           numeric(24, 4),
  unrealized_change  numeric(24, 4),
  income             numeric(24, 4),
  fees_taxes         numeric(24, 4),
  weights            jsonb,
  engine_version     text not null,
  computed_at        timestamptz not null default now(),
  primary key (user_id, month)
);
