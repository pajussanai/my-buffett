-- 0008 mb_api 최소 권한(권한 전용) — 초안(2026-12-07). 승인 전 db/drafts 에만 둔다(db/migrations 로 옮겨야 적용 대상이 된다).
--
-- 이유: 0005·0007 은 mb_api 에 사용자 표 20개 전부(SIUD, txn SIU, txn_revision SI)와 공용 표 4개 읽기를 준다.
--       API 코드(workers/src: resources·planning·holdings·instruments·app)가 실제로 쓰는 것은 그보다 좁다.
--       운영 DB 에는 2026-12-07 에 같은 내용을 직접 적용했다(docs/production-firebase-api-preparation-2026-12-07.md §5).
--       이 파일은 그 정책을 마이그레이션으로 고정한다. 새 DB 에서 0001~0007 을 적용하면 넓은 권한이 생기지만, 0008 이 바로 뒤에서 목표 상태로 맞춘다.
--       개발 DB 에 적용하면 개발·운영 권한이 같아진다.
-- 범위: mb_api 의 표 권한만 바꾼다. 표·열·색인·함수·RLS·정책·데이터·mb_ingest·시퀀스·함수 실행 권한은 그대로다.
-- 방식: 선언형. 대상 표의 mb_api 권한을 모두 회수(REVOKE ALL은 열 단위 권한도 함께 회수)하고, 목표 권한만 다시 준다.
--       같은 트랜잭션 안에서 실행하므로 중간 상태가 밖에 보이지 않는다. 몇 번 실행해도 결과가 같다(재실행 안전).
--       마지막에 실제 권한을 목표 표와 비교하고, 다르면 예외 → 트랜잭션 전체 취소.
--
-- 목표 권한(S=SELECT I=INSERT U=UPDATE D=DELETE), 근거는 API SQL:
--   account·asset·plan_item           SIUD  (삭제 경로: deleteAccount·deleteAsset·deleteDraftItems)
--   txn                               SIU   (삭제 표시만)
--   price_daily·settings_history·risk_policy·monthly_plan  SIU  (upsert·상태 변경만, 삭제 경로 없음)
--   target_allocation                 SID   (삭제 후 다시 넣음, UPDATE 경로 없음)
--   txn_revision                      I     (txn 수정 트리거가 삽입만, API 가 읽지 않음)
--   data_source·fx_daily·instrument·instrument_price_daily  S  (시장·기준 정보 읽기만)
--   analysis_run·asset_opinion·benchmark·evidence·manual_valuation·monthly_summary·opinion_outcome·
--   snapshot_daily·snapshot_position·watchlist   없음  (API 경로가 참조하지 않음)
--   ingest_log·schema_migrations·비공개 스키마      없음  (0005·0007 과 같음, 여기서 다시 확인만)
--
-- 안전 근거(2026-12-07 조사):
--   · 사용 중인 표의 트리거는 monthly_plan·plan_item·asset 만 읽고 txn_revision 에만 쓴다. 회수하는 표를 건드리지 않는다.
--   · 외래 키 검사·연쇄 삭제(부모 삭제 시 자식 표)는 표 소유자 권한으로 실행되므로 회수한 표가 있어도 계정·자산 삭제는 된다.
--   · ON CONFLICT DO UPDATE 는 INSERT·UPDATE·SELECT 가 필요하다 → upsert 표는 SIU 를 유지한다.
--   · 운영 DB 에서 API SQL 51개 전부를 mb_api 로 EXPLAIN(READ ONLY)해 권한 오류가 없음을 확인했다.
--     대조로 회수한 권한(watchlist 삽입·price_daily 삭제·instrument 수정·ingest_log 읽기)은 42501 이었다.
--
-- 옮길 때 함께 할 일(이 초안을 db/migrations 로 옮기는 승인 단계에서):
--   1) packages/mb_db/test/security_test.dart "mb_api 실제 CRUD" 수정이 필요하다.
--      out['visible'](사용자 표 20개 전부를 mb_api 로 조회)과 txn_revision 조회(revisions·revisionOwner)는 0008 뒤에는 42501 이다.
--      → 사용하는 표만 조회하고, 회수 표는 42501 을 기대하며, txn_revision 확인은 소유자로 바꾼다.
--      권한 표 시험("0005 … api.revDelete" 등)에는 0008 목표 권한 비교를 더한다.
--   2) 개발 DB 적용: dart run mb_db:db migrate --env dev.
--      개발 e2e 정리 스크립트(workers/scripts/e2e-*.mjs)는 소유자 주소를 쓰므로 영향이 없다.
--      mb-api-real 시험은 API SQL 만 쓰므로 영향이 없을 것으로 본다(적용 후 실행해 확인).
--   3) 운영 DB 적용: 승인 장치(migrate --env prod --approve …). 운영은 이미 같은 권한이라 결과가 바뀌지 않는다(no-op).
--      schema_migrations 에 0008 이 기록되어 개발·운영 마이그레이션 목록이 같아진다.
--   4) 나중에 API 가 회수한 표(예: watchlist·snapshot_*)를 쓰게 되면 그 기능의 마이그레이션에서 필요한 권한만 다시 준다.
--
-- 되돌리기(0005·0007 상태로 복구, 소유자로 실행, 트랜잭션 하나):
--   grant select, insert, update, delete on <사용자 표 20개 중 txn·txn_revision 제외 18개> to mb_api;
--   grant select, insert, update on txn to mb_api;
--   grant select, insert on txn_revision to mb_api;
--   grant select on data_source, fx_daily, instrument, instrument_price_daily to mb_api;
--   (스키마 이름은 적용한 스키마로. 데이터 변경 없음)

do $mig$
declare
  s text := current_schema();
  t text;
  r record;
  v_bad text := '';
  -- 표 → 목표 권한(문자: S I U D). 빈 문자열 = 권한 없음.
  target constant jsonb := jsonb_build_object(
    'account', 'SIUD', 'asset', 'SIUD', 'plan_item', 'SIUD',
    'txn', 'SIU',
    'price_daily', 'SIU', 'settings_history', 'SIU', 'risk_policy', 'SIU', 'monthly_plan', 'SIU',
    'target_allocation', 'SID',
    'txn_revision', 'I',
    'data_source', 'S', 'fx_daily', 'S', 'instrument', 'S', 'instrument_price_daily', 'S',
    'analysis_run', '', 'asset_opinion', '', 'benchmark', '', 'evidence', '', 'manual_valuation', '',
    'monthly_summary', '', 'opinion_outcome', '', 'snapshot_daily', '', 'snapshot_position', '', 'watchlist', '',
    'ingest_log', '', 'schema_migrations', '');
  v_have text;
begin
  -- ───────────── 0. 전제 확인 ─────────────
  if not exists (select 1 from pg_roles where rolname = 'mb_api') then
    raise exception '0008 중단: mb_api 역할이 없다(0005 먼저)';
  end if;
  select string_agg(k, ', ') into v_bad
    from jsonb_object_keys(target) k
   where to_regclass(format('%I.%I', s, k)) is null;
  if v_bad is not null then
    raise exception '0008 중단: 스키마 %에 없는 표: %', s, v_bad;
  end if;

  -- ───────────── 1. 회수 후 목표 권한만 부여(선언형) ─────────────
  for t in select k from jsonb_object_keys(target) k order by 1 loop
    execute format('revoke all on %I.%I from mb_api', s, t);
  end loop;
  for t, v_have in select key, value #>> '{}' from jsonb_each(target) order by 1 loop
    if v_have <> '' then
      execute format('grant %s on %I.%I to mb_api', concat_ws(', ',
        case when position('S' in v_have) > 0 then 'select' end,
        case when position('I' in v_have) > 0 then 'insert' end,
        case when position('U' in v_have) > 0 then 'update' end,
        case when position('D' in v_have) > 0 then 'delete' end), s, t);
    end if;
  end loop;

  -- ───────────── 2. 자체 검증: 실제 권한 = 목표 권한(TRUNCATE·REFERENCES·TRIGGER 없음, 다른 표 권한 없음) ─────────────
  v_bad := '';
  for r in
    select c.relname::text tbl,
           concat_ws('', case when has_table_privilege('mb_api', c.oid, 'SELECT') then 'S' end,
                         case when has_table_privilege('mb_api', c.oid, 'INSERT') then 'I' end,
                         case when has_table_privilege('mb_api', c.oid, 'UPDATE') then 'U' end,
                         case when has_table_privilege('mb_api', c.oid, 'DELETE') then 'D' end,
                         case when has_table_privilege('mb_api', c.oid, 'TRUNCATE') then 'T' end,
                         case when has_table_privilege('mb_api', c.oid, 'REFERENCES') then 'R' end,
                         case when has_table_privilege('mb_api', c.oid, 'TRIGGER') then 'G' end) have
      from pg_class c
     where c.relnamespace = s::regnamespace and c.relkind in ('r', 'p', 'v', 'm')
  loop
    if r.have is distinct from coalesce(target ->> r.tbl, '') then
      v_bad := v_bad || format(' %s(목표 %s, 실제 %s)', r.tbl, coalesce(target ->> r.tbl, '없음'), nullif(r.have, ''));
    end if;
  end loop;
  if v_bad <> '' then
    raise exception '0008 자체 검증 실패:%', v_bad;
  end if;
  if exists (select 1 from pg_roles where rolname = 'mb_api'
              and (rolsuper or rolcreaterole or rolcreatedb or rolreplication or rolbypassrls)) then
    raise exception '0008 자체 검증 실패: mb_api 에 과도한 역할 속성';
  end if;
  if has_schema_privilege('mb_api', s, 'CREATE') then
    raise exception '0008 자체 검증 실패: mb_api 가 스키마 %에 CREATE 권한을 가짐', s;
  end if;
end
$mig$;
