// 실제 Neon 개발 DB 에 workerd 에서 @neondatabase/serverless HTTP transaction() 으로 연결.
// 소유자(neondb_owner) 연결이며 모든 트랜잭션을 READ ONLY 로 보낸다. SELECT 만 실행한다
// (INSERT·UPDATE·DELETE·DDL·역할 변경 없음). mb_api 연결이 아니므로 "mb_api 인증 성공"으로 보지 않는다.
// NEON_TEST_URL 이 없으면 건너뛴다.
import { env } from 'cloudflare:test';
import { NeonDbError, neon } from '@neondatabase/serverless';
import { describe, expect, it } from 'vitest';
import { createHandler } from '../src/app';
import { mapDbError, neonDb, runAsUser } from '../src/db';
import { INGEST_SQL } from '../src/ingest/store';
import { REGISTRY_SQL } from '../src/ingest/registry';
import { INSTRUMENT_SQL } from '../src/instruments';
import { PLAN_SQL } from '../src/planning';
import { SQL } from '../src/resources';
import { MemoryLogger, makeToken, req, testDeps } from './helpers';
import { realOn } from './real-plans';

// 명령에서 MB_REAL_TESTS=neon-real 와 MB_REAL_CALLS 를 직접 지정했을 때만 실행(.dev.vars 의 키만으로는 실행되지 않음, test/real-plans.ts)
const ON = realOn(env.MB_REAL_TESTS, 'neon-real');

const url = env.NEON_TEST_URL;
const RO = { readOnly: true } as const;

describe.skipIf(!ON || !url)('Neon HTTP transaction() — 실제 개발 DB(읽기 전용)', () => {
  it('배열의 모든 SQL 이 같은 백엔드·같은 트랜잭션: PID·가상 트랜잭션 ID·트랜잭션 시작 시각 동일, READ ONLY', async () => {
    const sql = neon(url);
    const vx = "(select virtualtransaction from pg_locks where pid = pg_backend_pid() and locktype = 'virtualxid' limit 1)";
    const [a, b, c] = await sql.transaction(
      [
        sql.query(`select pg_backend_pid() as pid, ${vx} as vxid, now()::text as ts`),
        sql.query(`select pg_backend_pid() as pid, ${vx} as vxid, now()::text as ts`),
        sql.query("select current_setting('transaction_read_only') as ro, current_setting('transaction_isolation') as iso"),
      ],
      RO,
    );
    expect(a![0]).toEqual(b![0]);
    expect(a![0]!.vxid).toBeTruthy();
    expect(c![0]).toEqual({ ro: 'on', iso: 'read committed' });
  });

  it("set_config('mb.user_id', …, true) 는 같은 트랜잭션의 다음 SQL 에서 유지되고, 트랜잭션이 끝나면 사라진다", async () => {
    const sql = neon(url);
    const [, inside] = await sql.transaction(
      [
        sql.query("select set_config('mb.user_id', $1, true)", ['probe-uid']),
        sql.query("select current_setting('mb.user_id', true) as v"),
      ],
      RO,
    );
    expect(inside![0]!.v).toBe('probe-uid');
    const after = await sql.query("select coalesce(nullif(current_setting('mb.user_id', true), ''), '(none)') as v");
    expect(after[0]!.v).toBe('(none)');
    const [next] = await sql.transaction([sql.query("select coalesce(nullif(current_setting('mb.user_id', true), ''), '(none)') as v")], RO);
    expect(next![0]!.v).toBe('(none)');
  });

  it('isolationLevel 옵션 전달(RepeatableRead) — 설치 버전 1.2.1 의 옵션 이름 확인', async () => {
    const sql = neon(url);
    const [r] = await sql.transaction([sql.query("select current_setting('transaction_isolation') as iso")], {
      isolationLevel: 'RepeatableRead',
      readOnly: true,
    });
    expect(r![0]!.iso).toBe('repeatable read');
  });

  it('중간 SQL 오류 → 트랜잭션 전체 중단: 결과 없이 NeonDbError(SQLSTATE 22012), 앞 SQL 결과도 돌려주지 않음', async () => {
    const sql = neon(url);
    const e = await sql
      .transaction([sql.query("select set_config('mb.user_id', 'x', true)"), sql.query('select 1/0'), sql.query('select 2')], RO)
      .catch((x: unknown) => x);
    expect(e).toBeInstanceOf(NeonDbError);
    expect((e as NeonDbError).code).toBe('22012');
    expect(mapDbError(e).code).toBe('db_error');
  });

  it('mb_begin_request(엄격): 미등록 UID → 28000 으로 뒤 SQL 미실행, 비엄격 → unknown + mb_current_user() NULL', async () => {
    const db = neonDb(url, RO);
    const e = await runAsUser(db, { uid: 'probe-unregistered-uid', authTime: 1_700_000_000 }, [
      { text: 'select pg_sleep(5)', params: [] }, // 실행됐다면 5초 지연 — 실행되지 않아야 한다
    ]).catch((x: unknown) => x);
    expect((e as { code?: string }).code).toBe('account_unavailable');
    const sql = neon(url);
    const [st, cu] = await sql.transaction(
      [sql.query('select mb_begin_request($1, $2, false) as s', ['probe-unregistered-uid', 1_700_000_000]), sql.query('select mb_current_user() as u')],
      RO,
    );
    expect(st![0]!.s).toBe('unknown');
    expect(cu![0]!.u).toBeNull();
  });

  it('전체 경로(workerd → 토큰 검증 → Neon): 서명 정상·허용 UID 지만 DB 미등록 → 403 account_unavailable', async () => {
    const t = testDeps({ dbFor: (u) => neonDb(u, RO) });
    t.deps.config = { ...t.deps.config!, databaseUrl: url };
    const res = await createHandler(t.deps)(req('/auth/me', { token: await makeToken() }));
    expect(res.status).toBe(403);
    expect(await res.json()).toEqual({ error: 'account_unavailable' });
    expect((t.log as MemoryLogger).lines.join()).not.toContain(url);
  });
});

describe.skipIf(!ON || !url)('Phase 6 API SQL 정적 검증 — 실제 개발 DB, EXPLAIN 만(READ ONLY, 실행·쓰기 없음)', () => {
  it('계좌·자산·거래·시세·환율 SQL 이 실제 스키마(열·타입·제약)와 맞는다', async () => {
    const sql = neon(url);
    const id = '00000000-0000-4000-8000-000000000000';
    const samples: Record<keyof typeof SQL, unknown[]> = {
      listAccounts: [],
      insertAccount: ['a', 'b', 'brokerage', 'KRW', false, true, null],
      updateAccount: [id, 'a', 'b', 'brokerage', 'KRW', false, true, null],
      deleteAccount: [id],
      listAssets: [],
      insertAsset: ['a', null, null, 'KRW', 'kr_stock', 0, false, '{}'],
      updateAsset: [id, 'a', null, null, 'KRW', 'kr_stock', 0, false, '{}'],
      deleteAsset: [id],
      listTxns: [null, id, 10],
      insertTxn: [id, id, 'buy', '2026-11-30', null, '1', '1', 'KRW', null, '0', '0', null, 'none', null, null, null, null],
      updateTxn: [id, id, id, 'buy', '2026-11-30', null, '1', '1', 'KRW', null, '0', '0', null, 'none', null, null, null, null],
      deleteTxn: [id],
      latestPrices: [],
      upsertManualPrice: [id, '2026-11-30', '1', 'KRW'],
      latestFx: [],
      priceHistory: [id, '2026-01-01', '2026-12-01', 100],
      fxHistory: ['USD', '2026-01-01', '2026-12-01', 100],
      listSources: [],
      autoLatestPrices: [],
      autoPriceHistory: ['2026-01-01', '2026-12-01', 100],
    };
    const names = Object.keys(SQL) as (keyof typeof SQL)[];
    const plans = await sql.transaction(
      names.map((n) => sql.query(`explain ${SQL[n]}`, samples[n])),
      { readOnly: true },
    );
    expect(plans).toHaveLength(names.length);
    for (const p of plans) expect(p.length).toBeGreaterThan(0);
  });
});

describe.skipIf(!ON || !url)('Phase 7-3 수집 Worker SQL 정적 검증 — 실제 개발 DB, EXPLAIN 만(READ ONLY)', () => {
  it('수집·등록 SQL 이 0007 스키마와 맞는다', async () => {
    const sql = neon(url);
    const ingest: Record<keyof typeof INGEST_SQL, unknown[]> = {
      activeInstruments: [],
      previousPrices: [['UPBIT:KRW-BTC'], '2026-12-02'],
      previousFx: [['USD'], '2026-12-02'],
      upsertPrices: ['[]'],
      upsertFx: ['[]'],
      expireStale: ['fx'],
      startRun: ['fx'],
      finishRun: [1, 'ok', 0, null],
    };
    const registry: Record<keyof typeof REGISTRY_SQL, unknown[]> = {
      search: ['BTC', 10],
      get: ['UPBIT:KRW-BTC'],
      insert: ['UPBIT:KRW-BTC', 'x', 'crypto', 'KRW', 'upbit', 'KRW-BTC', '{}'],
      update: ['UPBIT:KRW-BTC', null, null, null],
      runs: [10],
    };
    const qs = [
      ...(Object.keys(ingest) as (keyof typeof INGEST_SQL)[]).map((n) => sql.query(`explain ${INGEST_SQL[n]}`, ingest[n])),
      ...(Object.keys(registry) as (keyof typeof REGISTRY_SQL)[]).map((n) => sql.query(`explain ${REGISTRY_SQL[n]}`, registry[n])),
    ];
    const plans = await sql.transaction(qs, { readOnly: true });
    expect(plans).toHaveLength(qs.length);
  });
});

describe.skipIf(!ON || !url)('Phase 7-3.2 공용 종목 SQL 정적 검증 — 실제 개발 DB, EXPLAIN 만(READ ONLY)', () => {
  it('종목 검색·자산 연결·진단 SQL 이 0007 스키마와 맞는다', async () => {
    const sql = neon(url);
    const id = '00000000-0000-4000-8000-000000000000';
    const samples: Record<keyof typeof INSTRUMENT_SQL, unknown[]> = {
      search: ['삼성', 'KRW', 'stock', 10],
      assetLink: [id],
      link: [id, 'KRX:005930'],
      diagnose: [id, 'KRX:005930'],
    };
    const names = Object.keys(INSTRUMENT_SQL) as (keyof typeof INSTRUMENT_SQL)[];
    const plans = await sql.transaction(names.map((n) => sql.query(`explain ${INSTRUMENT_SQL[n]}`, samples[n])), { readOnly: true });
    expect(plans).toHaveLength(names.length);
  });
});

describe.skipIf(!ON || !url)('Phase 7-2 계획 SQL 정적 검증·RLS 확인 — 실제 개발 DB, EXPLAIN·카탈로그 조회만(READ ONLY)', () => {
  it('설정·계획 SQL 이 실제 스키마와 맞는다', async () => {
    const sql = neon(url);
    const id = '00000000-0000-4000-8000-000000000000';
    const items = JSON.stringify([{ asset_id: id, action: 'maintain', recommended_amount: '0' }]);
    const samples: Record<keyof typeof PLAN_SQL, unknown[]> = {
      budgetFor: ['2026-12-01'],
      budgetHistory: [],
      targetsFor: ['2026-12-01'],
      riskFor: ['2026-12-01'],
      upsertBudget: ['2026-12-01', '4000000', '1000000'],
      deleteTargets: ['2026-12-01'],
      insertTargets: ['2026-12-01', JSON.stringify([{ asset_class: 'kr_stock', target_weight: '1', max_weight: null }])],
      upsertRisk: ['2026-12-01', '0.05', '0.3', '0.2', 7, '{"default":"0.1"}'],
      setAssetTargets: [JSON.stringify([{ asset_id: id, w: '0.1' }])],
      listPlans: [10],
      listPlanItems: [10],
      getPlan: [id],
      getPlanItems: [id],
      activePlan: ['2026-12-01'],
      insertPlan: [id, '2026-12-01', '1000000', 'alloc-1', '{}', '100000'],
      insertItems: [id, items],
      updateDraft: [id, '{}', '100000'],
      deleteDraftItems: [id],
      approveItems: [id],
      approvePlan: [id],
      recordExecution: [id, '{}'],
      cancelPlan: [id],
    };
    const names = Object.keys(PLAN_SQL) as (keyof typeof PLAN_SQL)[];
    const plans = await sql.transaction(names.map((n) => sql.query(`explain ${PLAN_SQL[n]}`, samples[n])), { readOnly: true });
    expect(plans).toHaveLength(names.length);
    for (const p of plans) expect(p.length).toBeGreaterThan(0);
  });

  it('계획 관련 표 5개: RLS 켜짐·강제, 사용자 정책 4개씩, mb_api 는 RLS 우회 불가', async () => {
    const sql = neon(url);
    const tables = ['settings_history', 'target_allocation', 'risk_policy', 'monthly_plan', 'plan_item'];
    const [rls, pol, role] = await sql.transaction(
      [
        sql.query('select relname, relrowsecurity, relforcerowsecurity from pg_class where relname = any($1) and relkind = $2 order by relname', [tables, 'r']),
        sql.query('select tablename, count(*)::int as n from pg_policies where tablename = any($1) group by tablename order by tablename', [tables]),
        sql.query("select rolbypassrls from pg_roles where rolname = 'mb_api'"),
      ],
      { readOnly: true },
    );
    expect(rls).toHaveLength(5);
    for (const r of rls as any[]) expect([r.relname, r.relrowsecurity, r.relforcerowsecurity]).toEqual([r.relname, true, true]);
    for (const p of pol as any[]) expect(p.n, p.tablename).toBe(4);
    expect(pol).toHaveLength(5);
    expect((role as any[])[0].rolbypassrls).toBe(false);
  });
});

describe.skipIf(!ON)('Neon 연결 실패(존재하지 않는 호스트)', () => {
  it('드라이버 오류에 SQLSTATE 가 없고 → db_unavailable(503)로 바뀐다, 메시지에 비밀번호를 응답하지 않음', async () => {
    const db = neonDb('postgresql://nobody:not-a-real-password@db.invalid/neondb');
    const e = await runAsUser(db, { uid: 'uid-A', authTime: 1 }, []).catch((x: unknown) => x);
    expect((e as { code?: string }).code).toBe('db_unavailable');
    const t = testDeps({ dbFor: () => db });
    const res = await createHandler(t.deps)(req('/auth/me', { token: await makeToken() }));
    expect(res.status).toBe(503);
    expect(await res.text()).not.toContain('not-a-real-password');
  });
});
