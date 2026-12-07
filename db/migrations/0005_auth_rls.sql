-- 0005 인증 컨텍스트·역할·행 단위 접근 제어(docs/phase3-security.md §4~§6)
--
-- 구조: Flutter → (Firebase ID 토큰) → Workers(토큰 검증·허용 UID 확인) → Neon(mb_api, RLS)
--   · DB 는 Firebase 토큰을 검증하지 않는다. 신원 확인의 신뢰 경계는 Workers 다.
--   · Workers 는 요청마다 한 트랜잭션의 첫 SQL 로 mb_begin_request(uid, auth_time) 를 부른다.
--     이 함수만 유효한 사용자 컨텍스트(mb.user_id + HMAC 서명 mb.ctx_sig)를 만들 수 있다.
--   · RLS 정책은 서명까지 검증하는 mb_current_user() 만 믿는다(직접 set_config 위조 무효).
--   · 잔여 위험(UID 위임): mb_api 자격을 가진 쪽은 mb_begin_request 에 임의 UID 를 넘길 수 있다.
--     그래서 활성 사용자를 DB 에서 1명으로 강제해 피해를 그 사용자로 한정한다. 다중 사용자 확장 전에는
--     DB 쪽 토큰 검증이 필요하다.
--
-- 이름: 앱 스키마가 public 이면 비공개 스키마는 mb_private, 시험용 임시 스키마(mb_test_*)면
-- <스키마>_private 를 쓴다(기존 통합 테스트가 임시 스키마에 전체 마이그레이션을 적용하기 때문).
-- 역할(mb_api, mb_ingest)은 클러스터 전역이라 이미 있으면 속성만 검사한다.
-- 역할은 NOLOGIN 으로 만든다. 비밀번호(LOGIN)와 사용자 등록은 CLI(mb_db:db roles / users)로 한다.

-- HMAC·난수(pgcrypto). 임시 스키마가 지워질 때 함께 지워지지 않도록 public 에 둔다.
create extension if not exists pgcrypto with schema public;

do $mig$
declare
  s text := current_schema();
  p text := case when current_schema() = 'public' then 'mb_private' else current_schema() || '_private' end;
  t text;
  -- 사용자 데이터 표 20개(0004 이후 모두 user_id NOT NULL). 소유권 이전 순서상 부모를 앞에 둔다.
  user_tables constant text[] := array[
    'settings_history', 'account', 'asset', 'analysis_run', 'monthly_plan', 'target_allocation',
    'risk_policy', 'snapshot_daily', 'monthly_summary',
    'txn', 'txn_revision', 'benchmark', 'watchlist', 'snapshot_position', 'plan_item',
    'asset_opinion', 'evidence', 'opinion_outcome', 'manual_valuation', 'price_daily'];
  v_missing text;
begin
  -- ───────────── 1. 역할 ─────────────
  if not exists (select 1 from pg_roles where rolname = 'mb_api') then
    create role mb_api nologin nobypassrls noinherit;
  end if;
  if not exists (select 1 from pg_roles where rolname = 'mb_ingest') then
    create role mb_ingest nologin nobypassrls noinherit;
  end if;
  if exists (select 1 from pg_roles where rolname in ('mb_api', 'mb_ingest')
               and (rolsuper or rolbypassrls or rolcreaterole or rolcreatedb or rolreplication)) then
    raise exception '0005 중단: mb_api/mb_ingest 에 과도한 속성(SUPERUSER·BYPASSRLS·CREATEROLE·CREATEDB·REPLICATION)';
  end if;
  if exists (select 1 from pg_auth_members m join pg_roles r on r.oid = m.member
              where r.rolname in ('mb_api', 'mb_ingest')) then
    raise exception '0005 중단: mb_api/mb_ingest 가 다른 역할의 구성원이다(권한 상속 위험)';
  end if;
  alter role mb_api set statement_timeout = '15s';
  alter role mb_ingest set statement_timeout = '120s';

  -- ───────────── 2. 비공개 스키마 ─────────────
  execute format('create schema %I', p);
  execute format('revoke all on schema %I from public', p);

  execute format($q$
    create table %I.app_user (
      uid           text primary key check (length(uid) between 1 and 128),
      status        text not null check (status in ('active', 'disabled', 'deleted')),
      revoked_after bigint not null default 0 check (revoked_after >= 0),  -- 정수 초. auth_time <= 이 값이면 거부
      created_at    timestamptz not null default now(),
      updated_at    timestamptz not null default now())$q$, p);
  execute format('comment on table %I.app_user is %L', p,
    '앱 사용자(Firebase UID). 1인 앱: 활성(active) 사용자는 최대 1명. 교체 순서: 기존 비활성화 → 새 UID 등록(rotate_uid)');
  -- 활성 사용자는 DB 전체에서 최대 1명
  execute format($q$create unique index app_user_one_active on %I.app_user ((true)) where status = 'active'$q$, p);

  execute format($q$
    create table %I.ctx_key (
      id int primary key default 1 check (id = 1),
      k  bytea not null check (length(k) >= 32))$q$, p);
  execute format('insert into %I.ctx_key (k) values (public.gen_random_bytes(32))', p);
  execute format('comment on table %I.ctx_key is %L', p, '컨텍스트 서명용 HMAC 키. DB 밖으로 내보내지 않는다. 교체 = 이 행 갱신');
  execute format('revoke all on all tables in schema %I from public', p);

  -- ───────────── 3. 함수 ─────────────
  -- 모든 SECURITY DEFINER 함수: search_path 고정(pg_catalog, 비공개 스키마, pg_temp 맨 끝), 참조는 전부 스키마 이름으로.

  -- 서명: 사용자|백엔드 PID|트랜잭션 시작 시각 → 같은 트랜잭션에서만 유효(다른 트랜잭션 재사용 불가)
  execute format($f$
    create function %1$I.ctx_sig(p_uid text) returns text
    language sql stable security definer
    set search_path = pg_catalog, %1$I, pg_temp
    as $b$
      select encode(public.hmac(convert_to(p_uid || '|' || pg_backend_pid() || '|' || now()::text, 'UTF8'),
                                (select k from %1$I.ctx_key where id = 1), 'sha256'), 'hex')
    $b$$f$, p);

  -- 요청 시작: Workers 가 검증한 uid·auth_time 으로 컨텍스트를 만든다. 한 트랜잭션의 첫 SQL.
  execute format($f$
    create function %1$I.mb_begin_request(p_uid text, p_auth_time bigint, p_strict boolean default true)
    returns text
    language plpgsql security definer
    set search_path = pg_catalog, %2$I, pg_temp
    as $b$
    declare
      v_status text;
      v_rev    bigint;
      v_res    text;
    begin
      if p_uid is null or p_auth_time is null or p_auth_time < 0 then
        v_res := 'invalid';
      elsif p_auth_time > extract(epoch from now())::bigint + 300 then
        v_res := 'invalid';                                   -- 미래 auth_time(시계 오차 5분 초과)
      else
        select status, revoked_after into v_status, v_rev from %2$I.app_user where uid = p_uid;
        if not found then v_res := 'unknown';
        elsif v_status <> 'active' then v_res := v_status;     -- disabled / deleted
        elsif p_auth_time <= v_rev then v_res := 'revoked';
        else v_res := 'ok';
        end if;
      end if;
      if v_res = 'ok' then
        perform set_config('mb.user_id', p_uid, true);
        perform set_config('mb.ctx_sig', %2$I.ctx_sig(p_uid), true);
      else
        perform set_config('mb.user_id', '', true);
        perform set_config('mb.ctx_sig', '', true);
        if p_strict then
          raise exception 'mb_auth:%%', v_res using errcode = '28000';
        end if;
      end if;
      return v_res;
    end
    $b$$f$, s, p);

  -- 현재 사용자: 서명이 맞을 때만 uid, 아니면 NULL(→ RLS 0행, 삽입 거부)
  execute format($f$
    create function %1$I.mb_current_user() returns text
    language plpgsql stable security definer
    set search_path = pg_catalog, %2$I, pg_temp
    as $b$
    declare
      v text := nullif(current_setting('mb.user_id', true), '');
    begin
      if v is null then
        return null;
      end if;
      if current_setting('mb.ctx_sig', true) is distinct from %2$I.ctx_sig(v) then
        return null;
      end if;
      return v;
    end
    $b$$f$, s, p);

  -- 세션 폐기: 'all' = 모든 기기 로그아웃, 'others' = 현재 세션(auth_time)만 남기고 이전 세션 차단.
  -- revoked_after 는 증가만 한다. 목표값은 서버 현재 시각(+0)을 넘지 않게 자른다(미래 값으로 자기 계정을 잠그는 것 방지).
  execute format($f$
    create function %1$I.mb_revoke_sessions(p_mode text, p_iat bigint default null, p_auth_time bigint default null)
    returns bigint
    language plpgsql security definer
    set search_path = pg_catalog, %2$I, pg_temp
    as $b$
    declare
      v_uid    text := %1$I.mb_current_user();
      v_now    bigint := extract(epoch from now())::bigint;
      v_target bigint;
      v_new    bigint;
    begin
      if v_uid is null then
        raise exception 'mb_auth:no_context' using errcode = '28000';
      end if;
      if p_mode = 'all' then
        v_target := greatest(v_now, least(coalesce(p_iat, 0), v_now));
      elsif p_mode = 'others' then
        if p_auth_time is null then
          raise exception 'others 모드에는 auth_time 이 필요합니다' using errcode = '22023';
        end if;
        v_target := least(p_auth_time - 1, v_now);
      else
        raise exception '알 수 없는 mode: %%', p_mode using errcode = '22023';
      end if;
      update %2$I.app_user
         set revoked_after = greatest(revoked_after, v_target), updated_at = now()
       where uid = v_uid and status = 'active'
      returning revoked_after into v_new;
      if v_new is null then
        raise exception 'mb_auth:inactive' using errcode = '28000';
      end if;
      if p_mode = 'all' then                                -- 같은 트랜잭션의 뒤 SQL 도 더는 접근 못 하게
        perform set_config('mb.user_id', '', true);
        perform set_config('mb.ctx_sig', '', true);
      end if;
      return v_new;
    end
    $b$$f$, s, p);

  -- 관리자 전용 UID 교체(계정 복구): 소유자만 실행. 한 트랜잭션에서 전부 되거나 전부 안 된다.
  --   1) 기존 UID 비활성화 + 폐기  2) 모든 사용자 표 user_id 이전(ON UPDATE CASCADE, 검사는 끝에서)
  --   3) 새 UID 활성 등록(마지막. 여기서 실패해도 1·2 가 함께 되돌려진다)
  -- 호출자 권한(SECURITY INVOKER) 함수다. search_path 에 앱 스키마를 넣는 이유: 연쇄 갱신 때 실행되는
  -- 0001~0004 트리거 함수가 표 이름을 스키마 없이 참조하기 때문(이 함수의 search_path 가 그대로 적용된다).
  execute format($f$
    create function %1$I.rotate_uid(p_old text, p_new text) returns bigint
    language plpgsql
    set search_path = pg_catalog, %2$I, %1$I, pg_temp
    as $b$
    declare
      v_tbl   text;
      v_n     bigint;
      v_total bigint := 0;
    begin
      if p_old is null or p_new is null or p_old = p_new then
        raise exception 'rotate_uid: 잘못된 UID' using errcode = '22023';
      end if;
      if not exists (select 1 from %1$I.app_user where uid = p_old) then
        raise exception 'rotate_uid: 기존 UID 가 등록되어 있지 않습니다' using errcode = '22023';
      end if;
      if exists (select 1 from %1$I.app_user where uid = p_new) then
        raise exception 'rotate_uid: 새 UID 가 이미 등록되어 있습니다' using errcode = '22023';
      end if;
      update %1$I.app_user
         set status = 'disabled',
             revoked_after = greatest(revoked_after, extract(epoch from now())::bigint),
             updated_at = now()
       where uid = p_old;
      set constraints all deferred;
      foreach v_tbl in array %3$L::text[] loop
        execute format('update %%I.%%I set user_id = $1 where user_id = $2', %2$L, v_tbl) using p_new, p_old;
      end loop;
      set constraints all immediate;
      foreach v_tbl in array %3$L::text[] loop
        execute format('select count(*) from %%I.%%I where user_id = $1', %2$L, v_tbl) into v_n using p_old;
        if v_n > 0 then
          raise exception 'rotate_uid: %% 에 기존 UID 행이 남았습니다', v_tbl;
        end if;
        execute format('select count(*) from %%I.%%I where user_id = $1', %2$L, v_tbl) into v_n using p_new;
        v_total := v_total + v_n;
      end loop;
      insert into %1$I.app_user (uid, status) values (p_new, 'active');
      return v_total;
    end
    $b$$f$, p, s, user_tables::text);

  -- 실행 권한 최소화: 공개 회수 후 mb_api 에 3개만. ctx_sig·rotate_uid 는 소유자 전용.
  execute format('alter default privileges in schema %I revoke execute on functions from public', s);
  execute format('revoke all on function %I.ctx_sig(text), %I.rotate_uid(text, text) from public', p, p);
  execute format('revoke all on function %1$I.mb_begin_request(text, bigint, boolean), %1$I.mb_current_user(), '
                 '%1$I.mb_revoke_sessions(text, bigint, bigint) from public', s);
  execute format('grant execute on function %1$I.mb_begin_request(text, bigint, boolean), %1$I.mb_current_user(), '
                 '%1$I.mb_revoke_sessions(text, bigint, bigint) to mb_api', s);

  -- ───────────── 4. 권한 ─────────────
  execute format('grant usage on schema %I to mb_api, mb_ingest', s);

  -- ───────────── 5. 사용자 표: 기본값 + ENABLE/FORCE RLS + 명령별 정책 ─────────────
  foreach t in array user_tables loop
    execute format('revoke all on %I.%I from public', s, t);
    execute format('alter table %I.%I alter column user_id set default %I.mb_current_user()', s, t, s);
    execute format('alter table %I.%I enable row level security', s, t);
    execute format('alter table %I.%I force row level security', s, t);
    execute format('create policy mb_api_select on %I.%I for select to mb_api '
                   'using (user_id = (select %I.mb_current_user()))', s, t, s);
    execute format('create policy mb_api_insert on %I.%I for insert to mb_api '
                   'with check (user_id = (select %I.mb_current_user()))', s, t, s);
    execute format('create policy mb_api_update on %I.%I for update to mb_api '
                   'using (user_id = (select %I.mb_current_user())) with check (user_id = (select %I.mb_current_user()))',
                   s, t, s, s);
    execute format('create policy mb_api_delete on %I.%I for delete to mb_api '
                   'using (user_id = (select %I.mb_current_user()))', s, t, s);
    if t = 'txn' then
      execute format('grant select, insert, update on %I.%I to mb_api', s, t);          -- 거래는 삭제 표시만
    elsif t = 'txn_revision' then
      execute format('grant select, insert on %I.%I to mb_api', s, t);                  -- 이력은 수정·삭제 불가(삽입은 트리거)
    else
      execute format('grant select, insert, update, delete on %I.%I to mb_api', s, t);
    end if;
  end loop;
  execute format('grant usage on sequence %s to mb_api', pg_get_serial_sequence(format('%I.txn_revision', s), 'id'));

  -- 공용 표: mb_api 읽기만, mb_ingest(공용 시세 수집) 읽기·쓰기. 시스템 표(schema_migrations)는 둘 다 접근 불가.
  execute format('revoke all on %1$I.data_source, %1$I.fx_daily, %1$I.ingest_log, %1$I.schema_migrations from public', s);
  execute format('grant select on %1$I.data_source, %1$I.fx_daily to mb_api', s);
  execute format('grant select, insert, update on %1$I.data_source, %1$I.fx_daily, %1$I.ingest_log to mb_ingest', s);
  execute format('grant usage on sequence %s to mb_ingest', pg_get_serial_sequence(format('%I.ingest_log', s), 'id'));

  -- ───────────── 6. 자체 검증(하나라도 어긋나면 파일 전체 되돌림) ─────────────
  select string_agg(c.relname, ', ') into v_missing
    from pg_class c
   where c.relnamespace = s::regnamespace and c.relkind = 'r'
     and exists (select 1 from pg_attribute a where a.attrelid = c.oid and a.attname = 'user_id' and not a.attisdropped)
     and (c.relname <> all (user_tables) or not (c.relrowsecurity and c.relforcerowsecurity));
  if v_missing is not null then
    raise exception '0005 중단: user_id 가 있으나 RLS 목록에 없거나 FORCE 가 꺼진 표: %', v_missing;
  end if;
end $mig$;
