-- 0004 소유권 일치(docs/phase3-security.md §3)
-- 0001~0003은 적용 기록(체크섬)이 있으므로 고치지 않고 여기서 바꾼다.
-- 0001 주석의 "0003에서 auth.user_id()와 RLS"는 실현되지 않았다: 인증은 Firebase + Workers 로 바뀌었고
-- RLS 는 0005 에서 붙인다.
--
-- 목표
--   1. user_id 가 없던 하위 표 6개에 user_id 를 넣고 부모에서 채운다(고아·불일치 데이터가 있으면 실패).
--   2. 사용자 표 사이의 모든 참조를 (id, user_id) 복합 외래키로 바꿔, 다른 사용자의 행을 참조할 수 없게 한다.
--   3. 모든 복합 외래키는 ON UPDATE CASCADE + DEFERRABLE INITIALLY IMMEDIATE:
--      관리자 계정 복구 때 user_id 를 한 트랜잭션에서 바꿀 수 있게 한다(여러 부모를 가진 행 때문에
--      검사를 커밋 시점으로 미룰 수 있어야 한다). 평소에는 즉시 검사한다.
--   4. NULL 이 될 수 있는 참조의 ON DELETE SET NULL 은 참조 열만 비운다(PG15+ 열 목록 문법).
--      user_id 까지 비우면 NOT NULL 위반이 되기 때문이다.

-- ───────────── 1. 하위 표 user_id 추가와 채우기 ─────────────
alter table plan_item        add column user_id text;
alter table asset_opinion    add column user_id text;
alter table evidence         add column user_id text;
alter table opinion_outcome  add column user_id text;
alter table manual_valuation add column user_id text;
alter table price_daily      add column user_id text;

update plan_item c        set user_id = p.user_id from monthly_plan p where p.id = c.plan_id;
update asset_opinion c    set user_id = p.user_id from analysis_run p where p.id = c.run_id;
update evidence c         set user_id = p.user_id from analysis_run p where p.id = c.run_id;
update opinion_outcome c  set user_id = p.user_id from asset_opinion p where p.id = c.opinion_id;
update manual_valuation c set user_id = p.user_id from asset p where p.id = c.asset_id;
update price_daily c      set user_id = p.user_id from asset p where p.id = c.asset_id;

-- 고아(부모 없음)·소유자 불일치가 하나라도 있으면 실패한다(파일 전체가 되돌려진다).
do $$
declare
  v_problems text[] := '{}';
  v_n bigint;
  r record;
begin
  for r in
    select * from (values
      ('plan_item: 계획 없음',            'select count(*) from plan_item where user_id is null'),
      ('asset_opinion: 분석 실행 없음',    'select count(*) from asset_opinion where user_id is null'),
      ('evidence: 분석 실행 없음',         'select count(*) from evidence where user_id is null'),
      ('opinion_outcome: 의견 없음',       'select count(*) from opinion_outcome where user_id is null'),
      ('manual_valuation: 자산 없음',      'select count(*) from manual_valuation where user_id is null'),
      ('price_daily: 자산 없음',           'select count(*) from price_daily where user_id is null'),
      ('plan_item ↔ asset 소유자',        'select count(*) from plan_item c join asset p on p.id = c.asset_id where p.user_id <> c.user_id'),
      ('plan_item ↔ asset_opinion 소유자', 'select count(*) from plan_item c join asset_opinion p on p.id = c.opinion_id where p.user_id <> c.user_id'),
      ('asset_opinion ↔ asset 소유자',    'select count(*) from asset_opinion c join asset p on p.id = c.asset_id where p.user_id <> c.user_id'),
      ('evidence ↔ asset 소유자',         'select count(*) from evidence c join asset p on p.id = c.asset_id where p.user_id <> c.user_id'),
      ('monthly_plan ↔ analysis_run 소유자', 'select count(*) from monthly_plan c join analysis_run p on p.id = c.run_id where p.user_id <> c.user_id'),
      ('txn ↔ plan_item 소유자',          'select count(*) from txn c join plan_item p on p.id = c.plan_item_id where p.user_id <> c.user_id'),
      ('txn_revision ↔ txn 소유자',       'select count(*) from txn_revision c join txn p on p.id = c.txn_id where p.user_id <> c.user_id')
    ) as t(label, sql)
  loop
    execute r.sql into v_n;
    if v_n > 0 then v_problems := v_problems || format('%s %s건', r.label, v_n); end if;
  end loop;
  if cardinality(v_problems) > 0 then
    raise exception '0004 중단: 고아·소유자 불일치 데이터 — %', array_to_string(v_problems, ', ')
      using errcode = 'foreign_key_violation';
  end if;
end $$;

alter table plan_item        alter column user_id set not null;
alter table asset_opinion    alter column user_id set not null;
alter table evidence         alter column user_id set not null;
alter table opinion_outcome  alter column user_id set not null;
alter table manual_valuation alter column user_id set not null;
alter table price_daily      alter column user_id set not null;

-- 하위 표에 user_id 없이 넣으면 부모의 소유자로 채운다(기존 저장소·배치 코드 호환).
-- 다른 사용자의 부모를 가리키면 채워진 값과 무관하게 아래 복합 외래키가 거부한다.
create function mb_fill_owner_from_parent() returns trigger
language plpgsql as $$
begin
  if new.user_id is null then
    case tg_table_name
      when 'plan_item' then
        execute format('select user_id from %I.monthly_plan where id = $1', tg_table_schema) into new.user_id using new.plan_id;
      when 'asset_opinion', 'evidence' then
        execute format('select user_id from %I.analysis_run where id = $1', tg_table_schema) into new.user_id using new.run_id;
      when 'opinion_outcome' then
        execute format('select user_id from %I.asset_opinion where id = $1', tg_table_schema) into new.user_id using new.opinion_id;
      when 'manual_valuation', 'price_daily' then
        execute format('select user_id from %I.asset where id = $1', tg_table_schema) into new.user_id using new.asset_id;
    end case;
  end if;
  return new;
end $$;
create trigger plan_item_fill_owner        before insert on plan_item        for each row execute function mb_fill_owner_from_parent();
create trigger asset_opinion_fill_owner    before insert on asset_opinion    for each row execute function mb_fill_owner_from_parent();
create trigger evidence_fill_owner         before insert on evidence         for each row execute function mb_fill_owner_from_parent();
create trigger opinion_outcome_fill_owner  before insert on opinion_outcome  for each row execute function mb_fill_owner_from_parent();
create trigger manual_valuation_fill_owner before insert on manual_valuation for each row execute function mb_fill_owner_from_parent();
create trigger price_daily_fill_owner      before insert on price_daily      for each row execute function mb_fill_owner_from_parent();

-- ───────────── 2. 복합 키 대상(부모 표) ─────────────
alter table analysis_run  add constraint analysis_run_id_user_unique  unique (id, user_id);
alter table monthly_plan  add constraint monthly_plan_id_user_unique  unique (id, user_id);
alter table plan_item     add constraint plan_item_id_user_unique     unique (id, user_id);
alter table asset_opinion add constraint asset_opinion_id_user_unique unique (id, user_id);
alter table txn           add constraint txn_id_user_unique           unique (id, user_id);
-- account·asset 은 0003 에서 이미 unique (id, user_id)

-- ───────────── 3. 외래키 교체 ─────────────
-- 단일 외래키(0001·0002)와 ON UPDATE 동작이 없던 0003 복합 외래키를 모두 다시 만든다.
alter table txn               drop constraint txn_account_owner_fk,
                              drop constraint txn_asset_owner_fk,
                              drop constraint txn_plan_item_fk;
alter table txn_revision      drop constraint txn_revision_txn_id_fkey;
alter table price_daily       drop constraint price_daily_asset_id_fkey;
alter table manual_valuation  drop constraint manual_valuation_asset_id_fkey;
alter table benchmark         drop constraint benchmark_asset_owner_fk;
alter table watchlist         drop constraint watchlist_asset_owner_fk;
alter table evidence          drop constraint evidence_run_id_fkey,
                              drop constraint evidence_asset_id_fkey;
alter table asset_opinion     drop constraint asset_opinion_run_id_fkey,
                              drop constraint asset_opinion_asset_id_fkey;
alter table opinion_outcome   drop constraint opinion_outcome_opinion_id_fkey;
alter table monthly_plan      drop constraint monthly_plan_run_id_fkey;
alter table plan_item         drop constraint plan_item_plan_id_fkey,
                              drop constraint plan_item_asset_id_fkey,
                              drop constraint plan_item_opinion_id_fkey;
alter table snapshot_position drop constraint snapshot_position_account_owner_fk,
                              drop constraint snapshot_position_asset_owner_fk;

alter table txn add
  constraint txn_account_owner_fk foreign key (account_id, user_id) references account (id, user_id)
    on update cascade on delete restrict deferrable initially immediate,
  add constraint txn_asset_owner_fk foreign key (asset_id, user_id) references asset (id, user_id)
    on update cascade on delete restrict deferrable initially immediate,
  add constraint txn_plan_item_owner_fk foreign key (plan_item_id, user_id) references plan_item (id, user_id)
    on update cascade on delete set null (plan_item_id) deferrable initially immediate;

alter table txn_revision add
  constraint txn_revision_txn_owner_fk foreign key (txn_id, user_id) references txn (id, user_id)
    on update cascade on delete cascade deferrable initially immediate;

alter table price_daily add
  constraint price_daily_asset_owner_fk foreign key (asset_id, user_id) references asset (id, user_id)
    on update cascade on delete cascade deferrable initially immediate;

alter table manual_valuation add
  constraint manual_valuation_asset_owner_fk foreign key (asset_id, user_id) references asset (id, user_id)
    on update cascade on delete cascade deferrable initially immediate;

alter table benchmark add
  constraint benchmark_asset_owner_fk foreign key (asset_id, user_id) references asset (id, user_id)
    on update cascade on delete cascade deferrable initially immediate;

alter table watchlist add
  constraint watchlist_asset_owner_fk foreign key (asset_id, user_id) references asset (id, user_id)
    on update cascade on delete cascade deferrable initially immediate;

alter table evidence add
  constraint evidence_run_owner_fk foreign key (run_id, user_id) references analysis_run (id, user_id)
    on update cascade on delete cascade deferrable initially immediate,
  add constraint evidence_asset_owner_fk foreign key (asset_id, user_id) references asset (id, user_id)
    on update cascade on delete set null (asset_id) deferrable initially immediate;

alter table asset_opinion add
  constraint asset_opinion_run_owner_fk foreign key (run_id, user_id) references analysis_run (id, user_id)
    on update cascade on delete cascade deferrable initially immediate,
  add constraint asset_opinion_asset_owner_fk foreign key (asset_id, user_id) references asset (id, user_id)
    on update cascade on delete cascade deferrable initially immediate;

alter table opinion_outcome add
  constraint opinion_outcome_opinion_owner_fk foreign key (opinion_id, user_id) references asset_opinion (id, user_id)
    on update cascade on delete cascade deferrable initially immediate;

alter table monthly_plan add
  constraint monthly_plan_run_owner_fk foreign key (run_id, user_id) references analysis_run (id, user_id)
    on update cascade on delete set null (run_id) deferrable initially immediate;

alter table plan_item add
  constraint plan_item_plan_owner_fk foreign key (plan_id, user_id) references monthly_plan (id, user_id)
    on update cascade on delete cascade deferrable initially immediate,
  add constraint plan_item_asset_owner_fk foreign key (asset_id, user_id) references asset (id, user_id)
    on update cascade on delete restrict deferrable initially immediate,
  add constraint plan_item_opinion_owner_fk foreign key (opinion_id, user_id) references asset_opinion (id, user_id)
    on update cascade on delete set null (opinion_id) deferrable initially immediate;

alter table snapshot_position add
  constraint snapshot_position_account_owner_fk foreign key (account_id, user_id) references account (id, user_id)
    on update cascade on delete cascade deferrable initially immediate,
  add constraint snapshot_position_asset_owner_fk foreign key (asset_id, user_id) references asset (id, user_id)
    on update cascade on delete cascade deferrable initially immediate;

-- 외래키 열 색인(부모 삭제·갱신 때 하위 표 전체 검색 방지). txn 은 0001 색인이 있다.
create index txn_plan_item on txn (plan_item_id) where plan_item_id is not null;
create index txn_revision_txn on txn_revision (txn_id);
create index evidence_asset on evidence (asset_id) where asset_id is not null;
create index asset_opinion_run on asset_opinion (run_id);
create index asset_opinion_asset on asset_opinion (asset_id);
create index monthly_plan_run on monthly_plan (run_id) where run_id is not null;
create index plan_item_asset on plan_item (asset_id);
create index plan_item_opinion on plan_item (opinion_id) where opinion_id is not null;
create index manual_valuation_asset on manual_valuation (asset_id);
create index benchmark_asset on benchmark (asset_id);
create index watchlist_asset on watchlist (asset_id);
create index snapshot_position_account on snapshot_position (account_id);
create index snapshot_position_asset on snapshot_position (asset_id);

-- ───────────── 4. 소유권만 바뀌는 갱신은 업무 트리거가 막지 않는다 ─────────────
-- 계정 복구(user_id 일괄 변경)는 ON UPDATE CASCADE 로 하위 표까지 바뀐다. 이때
--   · 거래 수정 이력(0001): 내용 변경이 아니므로 이력을 남기지 않는다(옛 user_id 로 남기면 외래키 위반).
--   · 승인된 계획 잠금(0003): 소유권 이전은 계획 내용 수정이 아니므로 허용한다.
-- user_id 를 다른 사용자로 바꾸는 것은 관리자(소유자) 경로에서만 가능하다(0005: mb_api 는 RLS WITH CHECK 로 차단).
create or replace function mb_txn_revision() returns trigger
language plpgsql as $$
begin
  if old.user_id is distinct from new.user_id then
    return new;
  end if;
  insert into txn_revision (txn_id, user_id, before_row)
  values (old.id, old.user_id, to_jsonb(old));
  return new;
end $$;

create or replace function mb_lock_approved_plan() returns trigger
language plpgsql as $$
declare
  v_status text;
begin
  if tg_op = 'UPDATE' and old.user_id is distinct from new.user_id
     and (to_jsonb(old) - 'user_id') = (to_jsonb(new) - 'user_id') then
    return new;
  end if;
  select status into v_status
    from monthly_plan
   where id = coalesce(new.plan_id, old.plan_id)
     for no key update;
  if v_status in ('approved', 'done') then
    raise exception '승인된 계획의 항목은 수정할 수 없습니다' using errcode = 'check_violation';
  end if;
  return coalesce(new, old);
end $$;
