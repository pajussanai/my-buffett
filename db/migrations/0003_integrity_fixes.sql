-- 0003 무결성·동시성 수정(검토 보고서 docs/review-2026-11-26.md F1·F2·F5, CU 사용량 대책)
-- 0001·0002는 이미 적용된 것으로 기록되므로 고치지 않고 여기서 바꾼다.

-- ───────────── 1. 월간 계획 동시 저장: 예산 초과 방지 ─────────────
-- 문제: 합계 검사(커밋 시점)는 다른 트랜잭션의 아직 커밋 안 된 항목을 보지 못해
--       두 세션이 동시에 저장하면 합계가 예산을 넘었다(재현 20회 중 18회).
-- 수정: 항목을 넣기·고치기·지우기 "전"(BEFORE 트리거)에 계획 행을 잠가 같은 계획을
--       다루는 트랜잭션을 줄 세운다. 뒤 트랜잭션은 앞 트랜잭션이 끝난 뒤 진행하므로
--       커밋 시점 합계 검사가 앞서 커밋된 항목까지 본다.
--       (합계 검사 트리거 안에서 잠그면 외래키의 공유 잠금과 엇갈려 교착 상태가 났다.)
--       잠금은 FOR NO KEY UPDATE: 예산·상태 변경(UPDATE)과도 서로 줄을 선다.
create or replace function mb_lock_approved_plan() returns trigger
language plpgsql as $$
declare
  v_status text;
begin
  select status into v_status
    from monthly_plan
   where id = coalesce(new.plan_id, old.plan_id)
     for no key update;
  if v_status in ('approved', 'done') then
    raise exception '승인된 계획의 항목은 수정할 수 없습니다' using errcode = 'check_violation';
  end if;
  return coalesce(new, old);
end $$;

-- ───────────── 2. 예산을 항목 합계보다 낮게 바꾸는 것 차단 ─────────────
-- UPDATE 는 계획 행을 잠근 뒤 이 트리거를 실행하므로, 동시에 항목을 넣는 트랜잭션과 줄을 선다.
create function mb_check_plan_budget_update() returns trigger
language plpgsql as $$
declare
  v_rec numeric;
  v_app numeric;
begin
  select coalesce(sum(recommended_amount), 0), coalesce(sum(coalesce(approved_amount, 0)), 0)
    into v_rec, v_app
    from plan_item
   where plan_id = new.id;
  if v_rec > new.budget or v_app > new.budget then
    raise exception '예산을 계획 항목 합계보다 낮출 수 없습니다 (새 예산 %, 추천 합계 %, 승인 합계 %)',
      new.budget, v_rec, v_app using errcode = 'check_violation';
  end if;
  return new;
end $$;
create trigger monthly_plan_budget_update
  before update of budget on monthly_plan
  for each row when (new.budget < old.budget)
  execute function mb_check_plan_budget_update();

-- ───────────── 3. 종목코드 없는 상품(예금 등) 여러 개 등록 허용 ─────────────
-- 문제: unique nulls not distinct (user_id, exchange, symbol) 이라 코드 없는 상품이 2개부터 충돌.
-- 수정: 종목코드가 있을 때만 (사용자, 거래소, 코드)로 중복을 막는다. 거래소가 없으면 '' 로 본다.
alter table asset drop constraint asset_user_id_exchange_symbol_key;
create unique index asset_symbol_unique
  on asset (user_id, coalesce(exchange, ''), symbol)
  where symbol is not null;

-- ───────────── 4. 소유자 일치 외래키 ─────────────
-- 문제: 외래키가 id 만 확인해 다른 사용자의 계좌·자산을 참조하는 행을 저장할 수 있었다
--       (외래키 검사는 행 단위 접근 제어(RLS)로도 막히지 않는다).
-- 수정: (id, user_id) 복합 외래키. asset_id 가 null 인 행(입금 등)은 검사하지 않는다(MATCH SIMPLE).
alter table account add constraint account_id_user_unique unique (id, user_id);
alter table asset   add constraint asset_id_user_unique   unique (id, user_id);

alter table txn drop constraint txn_account_id_fkey;
alter table txn drop constraint txn_asset_id_fkey;
alter table txn add constraint txn_account_owner_fk
  foreign key (account_id, user_id) references account (id, user_id) on delete restrict;
alter table txn add constraint txn_asset_owner_fk
  foreign key (asset_id, user_id) references asset (id, user_id) on delete restrict;

-- 같은 문제가 있는 다른 사용자 표도 함께 맞춘다
alter table benchmark drop constraint benchmark_asset_id_fkey;
alter table benchmark add constraint benchmark_asset_owner_fk
  foreign key (asset_id, user_id) references asset (id, user_id) on delete cascade;

alter table watchlist drop constraint watchlist_asset_id_fkey;
alter table watchlist add constraint watchlist_asset_owner_fk
  foreign key (asset_id, user_id) references asset (id, user_id) on delete cascade;

alter table snapshot_position drop constraint snapshot_position_account_id_fkey;
alter table snapshot_position drop constraint snapshot_position_asset_id_fkey;
alter table snapshot_position add constraint snapshot_position_account_owner_fk
  foreign key (account_id, user_id) references account (id, user_id) on delete cascade;
alter table snapshot_position add constraint snapshot_position_asset_owner_fk
  foreign key (asset_id, user_id) references asset (id, user_id) on delete cascade;

-- ───────────── 5. 유휴 트랜잭션 60초 제한 ─────────────
-- 트랜잭션을 연 채 방치된 연결은 Neon 컴퓨트를 계속 켜 두어 무료 CU-시간을 소모한다.
-- 데이터베이스 단위 기본값이라 이후 새로 연결하는 모든 역할(배치·Data API)에 적용된다.
do $$
begin
  execute format('alter database %I set idle_in_transaction_session_timeout = %L',
                 current_database(), '60s');
end $$;
