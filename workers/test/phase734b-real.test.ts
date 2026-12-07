// Phase 7-3.4b 수집 뒤: 저장된 실제 시세 검증, 실제 재실행(중복 없음), 이상치·실패 격리(모의 응답 + 실제 DB),
// 권한, /portfolio·/history SQL·RLS(되돌리는 트랜잭션 안 mb_api 역할 — LOGIN 없이), 이 파일의 모의 실행 기록 정리.
// 국내(공공데이터포털)는 실제 응답 확인에 성공해 종목이 등록됐을 때만 실행한다(아니면 "건너뜀"으로 표시).
// 키·주소·비밀번호·UID 는 출력하지 않는다.
import { env } from 'cloudflare:test';
import { neon, Pool } from '@neondatabase/serverless';
import { describe, expect, it } from 'vitest';
import { type Db, neonDb } from '../src/db';
import { INSTRUMENT_SQL } from '../src/instruments';
import { kstDate } from '../src/ingest/normalize';
import { nyTime } from '../src/ingest/providers';
import { runJob, type RunDeps } from '../src/ingest/run';
import { SQL } from '../src/resources';
import { realOn } from './real-plans';

// 명령에서 MB_REAL_TESTS=phase734b-real 와 MB_REAL_CALLS 를 직접 지정했을 때만 실행(.dev.vars 의 키만으로는 실행되지 않음, test/real-plans.ts)
const ON = realOn(env.MB_REAL_TESTS, 'phase734b-real');

const KEY_D = env.DATAGOKR_KEY;
const KEY_T = env.TIINGO_KEY;
const ingestUrl = env.INGEST_DB_URL;
const ownerUrl = env.NEON_TEST_URL;
const today = kstDate(new Date());
const created: number[] = [];
const usIds = ['NASDAQ:AAPL', 'ARCA:SPY'];

async function owner<T = Record<string, any>>(text: string, params: unknown[] = []): Promise<T[]> {
  const sql = neon(ownerUrl);
  const [rows] = await sql.transaction([sql.query(text, params)], { readOnly: true });
  return rows as T[];
}
const hasKr = async () => Number((await owner<{ n: number }>("select count(*)::int n from instrument where id like 'KRX:%'"))[0]!.n) > 0;
const maxLogId = async () => Number((await owner<{ m: number }>('select coalesce(max(id), 0)::int m from ingest_log'))[0]!.m);
async function track<T>(fn: () => Promise<T>): Promise<T> {
  const before = await maxLogId();
  const r = await fn();
  created.push(...(await owner<{ id: number }>('select id::int from ingest_log where id > $1', [before])).map((x) => x.id));
  return r;
}
async function prices(prefix: string): Promise<Map<string, string>> {
  const rows = await owner("select instrument_id || '@' || price_date::text || '@' || source_id k, close::text v from instrument_price_daily where instrument_id like $1", [`${prefix}%`]);
  return new Map(rows.map((r) => [String(r.k), String(r.v)]));
}
function deps(db: Db, fetchImpl?: RunDeps['fetch']): RunDeps {
  return { db, fetch: fetchImpl ?? ((u, i) => fetch(u, i)), now: () => new Date(), keys: { datagokr: KEY_D, tiingo: KEY_T }, fxCurrencies: [], sleep: async () => undefined, userAgent: 'mb-collector-dev/0.1' };
}

describe.skipIf(!ON || !KEY_T || !ingestUrl || !ownerUrl)('7-3.4b B: 실제 시세·실패 처리·앱 반영', () => {
  it('저장된 국내 시세(종목이 등록된 경우만): 평일, KRW·양수, 오늘은 15:30 뒤에만, 중복 없음', async (ctx) => {
    if (!(await hasKr())) ctx.skip();
    const rows = await owner<{ id: string; d: string; c: string; cur: string; dow: number }>(
      "select instrument_id id, price_date::text d, close::text c, currency::text cur, extract(isodow from price_date)::int dow from instrument_price_daily where instrument_id like 'KRX:%' order by 1, 2",
    );
    expect(rows.every((x) => x.cur === 'KRW' && Number(x.c) > 0 && x.dow <= 5 && x.d <= today)).toBe(true);
    expect(new Set(rows.map((x) => `${x.id}@${x.d}`)).size).toBe(rows.length);
  });

  it('저장된 미국 시세: 뉴욕 거래일(평일)만, USD·양수, 17:30 ET 전 값 없음, 중복 없음', async () => {
    const rows = await owner<{ id: string; d: string; c: string; cur: string; dow: number }>(
      "select instrument_id id, price_date::text d, close::text c, currency::text cur, extract(isodow from price_date)::int dow from instrument_price_daily where instrument_id = any($1) order by 1, 2",
      [usIds],
    );
    for (const id of usIds) {
      const r = rows.filter((x) => x.id === id);
      console.log(JSON.stringify({ id, rows: r.length, from: r[0]?.d, to: r.at(-1)?.d }));
      expect(r.length, id).toBeGreaterThan(200);
      expect(r.every((x) => x.cur === 'USD' && Number(x.c) > 0 && x.dow <= 5), id).toBe(true);
      expect(Date.now() >= nyTime(r.at(-1)!.d, 17, 30), `${id} 최신 값은 준비 시각 뒤`).toBe(true);
    }
    expect(new Set(rows.map((x) => `${x.id}@${x.d}`)).size).toBe(rows.length);
  });

  it('실제 재실행(미국): 기존 행 그대로, 새 행은 새 거래일만', async () => {
    const db = neonDb(ingestUrl);
    const before = new Map([...(await prices('NASDAQ:')), ...(await prices('ARCA:'))]);
    const us = await runJob('us', deps(db));
    console.log(JSON.stringify({ us: [us.status, us.targets, us.saved, us.rejected.map((x) => x.reason)] }));
    expect(us.status).toBe('ok');
    const after = new Map([...(await prices('NASDAQ:')), ...(await prices('ARCA:'))]);
    for (const [k, v] of before) expect(after.get(k), k).toBe(v);
    const maxBefore = [...before.keys()].map((k) => k.split('@')[1]!).sort().at(-1)!;
    for (const k of after.keys()) if (!before.has(k)) expect(k.split('@')[1]! > maxBefore, k).toBe(true);
  });

  it('이상치 격리: 저장된 AAPL 최근 값을 1달러로 바꾸려는 응답 → 보류, 저장값 그대로', async () => {
    const db = neonDb(ingestUrl);
    const [us] = await owner<{ d: string; c: string }>("select price_date::text d, close::text c from instrument_price_daily where instrument_id = 'NASDAQ:AAPL' order by price_date desc limit 1");
    const usBad: RunDeps['fetch'] = async () => new Response(JSON.stringify([{ date: `${us!.d}T00:00:00.000Z`, close: 1 }]));
    const r = await track(() => runJob('us', deps(db, usBad)));
    expect(r.rejected.filter((x) => x.key === 'NASDAQ:AAPL').map((x) => x.reason)).toEqual(['suspicious_jump']);
    const [u2] = await owner<{ c: string }>("select close::text c from instrument_price_daily where instrument_id = 'NASDAQ:AAPL' and price_date = $1", [us!.d]);
    expect(u2!.c).toBe(us!.c);
  });

  it('공급자 실패 격리: SPY 만 503 → AAPL 은 계속(partial, 실제 호출), 네트워크 오류·인증 실패(401) → 저장 없음', async () => {
    const db = neonDb(ingestUrl);
    const p0 = await prices('');
    const part = await track(() => runJob('us', deps(db, (u, i) => (u.includes('/spy/') ? Promise.resolve(new Response('busy', { status: 503 })) : fetch(u, i)))));
    expect(part.status).toBe('partial');
    expect(part.rejected.map((x) => `${x.key}:${x.reason}`)).toEqual(['ARCA:SPY:server']);
    const net = await track(() =>
      runJob('us', deps(db, async () => {
        throw new TypeError('fetch failed');
      })),
    );
    const auth = await track(() => runJob('us', deps(db, async () => new Response('{"detail":"Invalid token."}', { status: 401 }))));
    expect([net.status, auth.status, auth.rejected[0]!.reason]).toEqual(['failed', 'failed', 'auth']);
    const p1 = await prices('');
    for (const [k, v] of p0) expect(p1.get(k), k).toBe(v);
  });

  it('권한(실제 카탈로그): mb_api 공용 시세 읽기만, mb_ingest 사용자 표 없음·삭제 없음, 둘 다 RLS 우회 없음', async () => {
    const check = async (role: string, table: string) =>
      (await owner<Record<string, boolean>>(`select ${['SELECT', 'INSERT', 'UPDATE', 'DELETE'].map((p) => `has_table_privilege($1, $2, '${p}') as "${p}"`).join(', ')}`, [role, table]))[0]!;
    expect(await check('mb_api', 'instrument_price_daily')).toEqual({ SELECT: true, INSERT: false, UPDATE: false, DELETE: false });
    expect(await check('mb_ingest', 'instrument_price_daily')).toEqual({ SELECT: true, INSERT: true, UPDATE: true, DELETE: false });
    for (const t of ['account', 'asset', 'txn', 'price_daily']) expect(Object.values(await check('mb_ingest', t)).some(Boolean), t).toBe(false);
    const roles = await owner<{ r: string; l: boolean; b: boolean }>("select rolname r, rolcanlogin l, rolbypassrls b from pg_roles where rolname in ('mb_api','mb_ingest') order by 1");
    expect(roles.map((x) => [x.r, x.l, x.b])).toEqual([['mb_api', false, false], ['mb_ingest', true, false]]);
  });

  it('/portfolio·/history SQL·RLS: 시험 자산(미국 주식·ETF)을 연결해 실제 시세 반환(되돌림)', async () => {
    const [{ uid }] = (await owner<{ uid: string }>("select uid from mb_private.app_user where status = 'active'")) as [{ uid: string }];
    const pool = new Pool({ connectionString: ownerUrl });
    const c = await pool.connect();
    const out: Record<string, any> = {};
    try {
      await c.query('begin');
      await c.query('grant mb_api to current_user');
      await c.query('set local role mb_api');
      out.noCtx = (await c.query(SQL.autoLatestPrices)).rows.length;
      await c.query('select mb_begin_request($1, $2, true)', [uid, Math.floor(Date.now() / 1000)]);
      const ids: Record<string, string> = {};
      for (const [key, cls, inst] of [['us', 'global_stock', 'NASDAQ:AAPL'], ['usetf', 'global_etf', 'ARCA:SPY']] as const) {
        const a = await c.query("insert into asset (name, symbol, exchange, currency, asset_class) values ($1, $2, 'E2E', 'USD', $3) returning id::text", [`E2E-734-${key}`, `E2E734${key}`, cls]);
        ids[key] = a.rows[0].id;
        out[`link_${key}`] = (await c.query(INSTRUMENT_SQL.link, [ids[key], inst])).rows.length;
      }
      out.wrongKind = (await c.query(INSTRUMENT_SQL.link, [ids.us, 'ARCA:SPY'])).rows.length; // 주식 자산 ↔ ETF 종목: 0행
      out.wrongCur = (await c.query(INSTRUMENT_SQL.link, [ids.us, 'UPBIT:KRW-BTC'])).rows.length; // USD 자산 ↔ KRW 종목: 0행
      const mine = new Set(Object.values(ids));
      out.auto = (await c.query(SQL.autoLatestPrices)).rows.filter((r: any) => mine.has(r.asset_id));
      out.hist = (await c.query(SQL.autoPriceHistory, ['2026-11-01', today, 20000])).rows.filter((r: any) => mine.has(r.asset_id)).length;
      out.instruments = (await c.query(INSTRUMENT_SQL.search, [null, null, null, 50])).rows.map((r: any) => r.id);
      out.fx = (await c.query(SQL.fxHistory, ['USD', '2026-11-01', today, 100])).rows.length;
      out.write = await c.query("savepoint s; update instrument_price_daily set close = 1 where instrument_id = 'NASDAQ:AAPL'").then(() => 'OK', (e: any) => e.code);
    } finally {
      await c.query('rollback').catch(() => undefined);
      c.release();
      await pool.end().catch(() => undefined);
    }
    expect(out.noCtx).toBe(0);
    expect([out.link_us, out.link_usetf, out.wrongKind, out.wrongCur]).toEqual([1, 1, 0, 0]);
    const latest = await owner<{ i: string; d: string; c: string }>(
      'select distinct on (instrument_id) instrument_id i, price_date::text d, close::text c from instrument_price_daily where instrument_id = any($1) order by instrument_id, price_date desc',
      [usIds],
    );
    expect(out.auto.map((r: any) => [r.instrument_id, r.price_date, r.close]).sort()).toEqual(latest.map((r) => [r.i, r.d, r.c]).sort());
    expect(out.auto.every((r: any) => r.currency === 'USD' && r.source_id === 'tiingo')).toBe(true);
    expect(out.hist).toBeGreaterThan(20);
    expect(out.fx).toBeGreaterThan(0); // USD 자산 평가용 환율(7-3.3 수집분)
    expect(out.instruments).toEqual(expect.arrayContaining([...usIds, 'UPBIT:KRW-BTC', 'UPBIT:KRW-ETH']));
    expect(out.write).toBe('42501');
    const [left] = await owner<{ a: number; m: number }>(
      "select (select count(*) from asset where name like 'E2E-%')::int a, (select count(*) from pg_auth_members m join pg_roles r on r.oid = m.roleid where r.rolname = 'mb_api' and (m.set_option or m.inherit_option))::int m",
    );
    expect([left!.a, left!.m]).toEqual([0, 0]);
  });

  it('정리: 이 파일의 모의 실행 기록만 삭제(소유자)', async () => {
    const ids = [...new Set(created)];
    const sql = neon(ownerUrl);
    await sql.transaction([sql.query('delete from ingest_log where id = any($1::bigint[])', [ids])]);
    expect((await owner<{ n: number }>('select count(*)::int n from ingest_log where id = any($1::bigint[])', [ids]))[0]!.n).toBe(0);
  });
});
