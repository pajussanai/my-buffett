// Phase 7-3.3 실제 개발 DB — 수집 뒤 단계(승인된 임시 mb_ingest LOGIN 동안만).
//   저장된 실제 환율·코인 시세 검증, 실제 재실행(중복 없음), 실패·부분 실패·비정상 가격·동시 실행(모의 응답 + 실제 DB),
//   /portfolio·/history SQL·RLS(소유자가 되돌리는 트랜잭션 안에서 mb_api 역할로 — mb_api LOGIN 없이, 시험 자산도 함께 되돌림),
//   이 파일이 만든 실행 기록만 정리. 주소·비밀번호·UID 는 출력하지 않는다.
import { env } from 'cloudflare:test';
import { neon, Pool } from '@neondatabase/serverless';
import { describe, expect, it } from 'vitest';
import { type Db, neonDb } from '../src/db';
import { INSTRUMENT_SQL } from '../src/instruments';
import { kstDate } from '../src/ingest/normalize';
import { runJob, type RunDeps } from '../src/ingest/run';
import { SQL } from '../src/resources';
import { realOn } from './real-plans';

// 명령에서 MB_REAL_TESTS=phase73b-real 와 MB_REAL_CALLS 를 직접 지정했을 때만 실행(.dev.vars 의 키만으로는 실행되지 않음, test/real-plans.ts)
const ON = realOn(env.MB_REAL_TESTS, 'phase73b-real');

const ingestUrl = env.INGEST_DB_URL;
const ownerUrl = env.NEON_TEST_URL;
const today = kstDate(new Date());
const created: number[] = []; // 이 파일의 모의 실행이 남긴 ingest_log id(정리 대상)

async function owner<T = Record<string, any>>(text: string, params: unknown[] = []): Promise<T[]> {
  const sql = neon(ownerUrl);
  const [rows] = await sql.transaction([sql.query(text, params)], { readOnly: true });
  return rows as T[];
}
const maxLogId = async () => Number((await owner<{ m: number }>('select coalesce(max(id), 0)::int m from ingest_log'))[0]!.m);
async function trackRuns<T>(fn: () => Promise<T>): Promise<T> {
  const before = await maxLogId();
  const r = await fn();
  const rows = await owner<{ id: number }>('select id::int from ingest_log where id > $1', [before]);
  created.push(...rows.map((x) => x.id));
  return r;
}
/** 표의 (키 → 값) 스냅샷 */
async function snapshot(table: 'fx' | 'price'): Promise<Map<string, string>> {
  const rows =
    table === 'fx'
      ? await owner("select base::text || '@' || rate_date::text || '@' || source_id k, rate::text v from fx_daily")
      : await owner("select instrument_id || '@' || price_date::text || '@' || source_id k, close::text v from instrument_price_daily");
  return new Map(rows.map((r) => [String(r.k), String(r.v)]));
}
const same = (a: Map<string, string>, b: Map<string, string>) => a.size === b.size && [...a].every(([k, v]) => b.get(k) === v);
function deps(db: Db, fetchImpl?: RunDeps['fetch']): RunDeps {
  return {
    db,
    fetch: fetchImpl ?? ((url, init) => fetch(url, init)),
    now: () => new Date(),
    keys: {},
    fxCurrencies: ['USD', 'JPY', 'EUR'],
    sleep: async () => undefined,
    userAgent: 'mb-collector-dev/0.1',
  };
}

describe.skipIf(!ON || !ingestUrl || !ownerUrl)('Phase 7-3.3 B: 실제 수집 결과·실패 처리·앱 반영', () => {
  it('실제 환율(Frankfurter): 응답 날짜만(주말 없음), 1 외화 = KRW 방향·범위, 같은 날 중복 없음, 미래 없음', async () => {
    const rows = await owner<{ base: string; d: string; r: string; dow: number }>(
      "select base::text, rate_date::text d, rate::text r, extract(isodow from rate_date)::int dow from fx_daily where source_id = 'frankfurter' order by base, rate_date",
    );
    const by = (b: string) => rows.filter((x) => x.base === b);
    for (const [b, lo, hi] of [['USD', 800, 2500], ['JPY', 3, 20], ['EUR', 900, 2500]] as const) {
      const r = by(b);
      expect(r.length, b).toBeGreaterThan(200); // 1년 백필(영업일)
      expect(r.every((x) => Number(x.r) > lo && Number(x.r) < hi), b).toBe(true);
    }
    expect(rows.some((x) => x.dow >= 6)).toBe(false); // ECB 는 주말 고시 없음 → 응답 날짜로 저장했다면 주말 날짜가 없다
    expect(rows.every((x) => x.d <= today)).toBe(true);
    expect(new Set(rows.map((x) => `${x.base}@${x.d}`)).size).toBe(rows.length);
  });

  it('실제 코인 시세(Upbit): 끝난 일봉만(KST 오늘 없음), KRW·양수·범위, 중복 없음', async () => {
    const rows = await owner<{ id: string; d: string; c: string; cur: string }>(
      "select instrument_id id, price_date::text d, close::text c, currency::text cur from instrument_price_daily where source_id = 'upbit' order by 1, 2",
    );
    for (const [id, lo, hi] of [['UPBIT:KRW-BTC', 1e7, 1e9], ['UPBIT:KRW-ETH', 1e5, 5e7]] as const) {
      const r = rows.filter((x) => x.id === id);
      expect(r.length, id).toBeGreaterThan(100);
      expect(r.every((x) => x.cur === 'KRW' && Number(x.c) > lo && Number(x.c) < hi), id).toBe(true);
      expect(r.at(-1)!.d < today, `${id} 진행 중 봉 없음`).toBe(true);
    }
    expect(new Set(rows.map((x) => `${x.id}@${x.d}`)).size).toBe(rows.length);
  });

  it('실제 재실행(환율·코인): 기존 행 그대로, 새 행은 새로 끝난 날짜만, 실행 기록 ok', async () => {
    const db = neonDb(ingestUrl);
    const fx0 = await snapshot('fx');
    const p0 = await snapshot('price');
    const r1 = await runJob('fx', deps(db));
    const r2 = await runJob('crypto', deps(db));
    expect([r1.status, r2.status]).toEqual(['ok', 'ok']);
    for (const [before, after] of [[fx0, await snapshot('fx')], [p0, await snapshot('price')]] as const) {
      for (const [k, v] of before) expect(after.get(k), k).toBe(v);
      const maxBefore = [...before.keys()].map((k) => k.split('@')[1]!).sort().at(-1)!;
      for (const k of after.keys()) if (!before.has(k)) expect(k.split('@')[1]! > maxBefore, `새 행 ${k}`).toBe(true);
    }
  });

  it('네트워크 오류가 계속되면(재시도 후 포기) failed, 환율·시세 변화 없음', async () => {
    const db = neonDb(ingestUrl);
    const fx0 = await snapshot('fx');
    const p0 = await snapshot('price');
    const fail: RunDeps['fetch'] = async () => {
      throw new TypeError('fetch failed');
    };
    const r = await trackRuns(() => runJob('fx', deps(db, fail)));
    const c = await trackRuns(() => runJob('crypto', deps(db, fail)));
    expect([r.status, c.status]).toEqual(['failed', 'failed']);
    expect(same(fx0, await snapshot('fx'))).toBe(true);
    expect(same(p0, await snapshot('price'))).toBe(true);
    const logs = await owner<{ status: string }>('select status from ingest_log where id = any($1::bigint[]) order by id', [created]);
    expect(logs.map((x) => x.status)).toEqual(['failed', 'failed']);
  });

  it('한 종목 실패(ETH 503)여도 BTC 는 계속(partial), 기존 값 보존', async () => {
    const db = neonDb(ingestUrl);
    const p0 = await snapshot('price');
    const r = await trackRuns(() =>
      runJob('crypto', deps(db, (url, init) => (url.includes('KRW-ETH') ? Promise.resolve(new Response('busy', { status: 503 })) : fetch(url, init)))),
    );
    expect(r.status).toBe('partial');
    expect(r.rejected.map((x) => `${x.key}:${x.reason}`)).toEqual(['UPBIT:KRW-ETH:server']);
    const p1 = await snapshot('price');
    for (const [k, v] of p0) expect(p1.get(k), k).toBe(v);
  });

  it('비정상 가격 격리: 저장된 BTC 최근 값을 1원으로 바꾸려는 응답 → 보류, 저장값 그대로', async () => {
    const db = neonDb(ingestUrl);
    const [last] = await owner<{ d: string; c: string }>(
      "select price_date::text d, close::text c from instrument_price_daily where instrument_id = 'UPBIT:KRW-BTC' order by price_date desc limit 1",
    );
    const bad: RunDeps['fetch'] = async (url) =>
      new Response(
        JSON.stringify([{ market: /KRW-(BTC|ETH)/.exec(url)![0], candle_date_time_kst: `${last!.d}T09:00:00`, trade_price: 1 }]),
        { status: 200 },
      );
    const r = await trackRuns(() => runJob('crypto', deps(db, bad)));
    expect(r.rejected.filter((x) => x.key === 'UPBIT:KRW-BTC').map((x) => x.reason)).toEqual(['suspicious_jump']);
    const [after] = await owner<{ c: string }>("select close::text c from instrument_price_daily where instrument_id = 'UPBIT:KRW-BTC' and price_date = $1", [last!.d]);
    expect(after!.c).toBe(last!.c);
  });

  it('동시 실행 차단(실제 고유 색인): 실행 중 기록이 있으면 skipped, 호출 없음', async () => {
    const sql = neon(ingestUrl);
    const [ins] = await sql.transaction([sql.query("insert into ingest_log (job, status, error) values ('crypto', 'running', 'E2E-LOCK-TEST') returning id::int")]);
    const lockId = (ins as any[])[0].id as number;
    created.push(lockId);
    let calls = 0;
    const r = await runJob('crypto', deps(neonDb(ingestUrl), async () => (calls++, new Response('[]'))));
    expect([r.status, calls]).toEqual(['skipped', 0]);
    await sql.transaction([sql.query("update ingest_log set status = 'failed', finished_at = now() where id = $1", [lockId])]);
    const [st] = await owner<{ n: number }>("select count(*)::int n from ingest_log where status = 'running'");
    expect(st!.n).toBe(0);
  });

  it('/portfolio·/history SQL·RLS: mb_api 역할로 실제 실행(되돌리는 트랜잭션 — 시험 자산·연결·역할 부여 모두 되돌림)', async () => {
    const [{ uid }] = (await owner<{ uid: string }>("select uid from mb_private.app_user where status = 'active'")) as [{ uid: string }];
    const pool = new Pool({ connectionString: ownerUrl });
    const c = await pool.connect();
    const out: Record<string, any> = {};
    try {
      await c.query('begin');
      await c.query('grant mb_api to current_user'); // 역할 전환용(되돌려짐)
      await c.query('set local role mb_api');
      out.noCtxAssets = (await c.query('select count(*)::int n from asset')).rows[0].n;
      out.noCtxAuto = (await c.query(SQL.autoLatestPrices)).rows.length;
      await c.query('select mb_begin_request($1, $2, true)', [uid, Math.floor(Date.now() / 1000)]);
      const a = await c.query(
        "insert into asset (name, symbol, exchange, currency, asset_class) values ('E2E-PRICE-TEST', 'E2E73', 'UPBIT', 'KRW', 'crypto') returning id::text",
      );
      const assetId = a.rows[0].id as string;
      out.link = (await c.query(INSTRUMENT_SQL.link, [assetId, 'UPBIT:KRW-BTC'])).rows;
      out.linkChange = (await c.query(INSTRUMENT_SQL.link, [assetId, "UPBIT:KRW-ETH"])).rows.length; // 연결 변경(ETH 도 KRW·crypto)
      await c.query(INSTRUMENT_SQL.link, [assetId, 'UPBIT:KRW-BTC']);
      await c.query(
        "insert into price_daily (asset_id, price_date, close, currency, price_kind, source_id, as_of) values ($1, '2026-11-01', 1000, 'KRW', 'close', 'manual', now())",
        [assetId],
      );
      out.assets = (await c.query(SQL.listAssets)).rows.filter((r: any) => r.id === assetId);
      out.auto = (await c.query(SQL.autoLatestPrices)).rows.filter((r: any) => r.asset_id === assetId);
      out.hist = (await c.query(SQL.autoPriceHistory, ['2026-11-01', today, 20000])).rows.filter((r: any) => r.asset_id === assetId);
      out.manual = (await c.query(SQL.latestPrices)).rows.filter((r: any) => r.asset_id === assetId);
      out.fxHist = (await c.query(SQL.fxHistory, ['USD', '2026-11-01', today, 100])).rows.length;
      out.writeInstrument = await c.query("savepoint s; update instrument set name = 'x' where id = 'UPBIT:KRW-BTC'").then(() => 'OK', (e: any) => e.code);
    } finally {
      await c.query('rollback').catch(() => undefined);
      c.release();
      await pool.end();
    }
    expect([out.noCtxAssets, out.noCtxAuto]).toEqual([0, 0]); // 컨텍스트 없으면 RLS 로 자산 0 → 자동 시세도 0
    expect(out.link).toHaveLength(1);
    expect(out.linkChange).toBe(1);
    expect(out.assets[0].instrument_id).toBe('UPBIT:KRW-BTC');
    const [btc] = await owner<{ d: string; c: string; n: number }>(
      "select max(price_date)::text d, (array_agg(close::text order by price_date desc))[1] c, count(*) filter (where price_date between '2026-11-01' and $1)::int n from instrument_price_daily where instrument_id = 'UPBIT:KRW-BTC'",
      [today],
    );
    expect(out.auto.map((r: any) => [r.price_date, r.close, r.currency, r.source_id])).toEqual([[btc!.d, btc!.c, 'KRW', 'upbit']]);
    expect(out.hist.length).toBe(btc!.n);
    expect(out.hist.every((r: any) => r.price_date <= today)).toBe(true);
    expect(out.manual.map((r: any) => [r.price_date, r.source_id])).toEqual([['2026-11-01', 'manual']]);
    expect(out.fxHist).toBeGreaterThan(0);
    expect(out.writeInstrument).toBe('42501');
    // 되돌림 확인: 시험 자산 없음, 소유자에게 mb_api 로 전환·상속할 수 있는 구성원 자격 없음
    // (역할을 만든 소유자의 admin_option 구성원 자격은 0005 때 PostgreSQL 이 자동으로 만든 것 — set·inherit 은 false)
    const [left] = await owner<{ a: number; m: number }>(
      "select (select count(*) from asset where name like 'E2E-%')::int a, (select count(*) from pg_auth_members m join pg_roles r on r.oid = m.roleid where r.rolname = 'mb_api' and (m.set_option or m.inherit_option))::int m",
    );
    expect([left!.a, left!.m]).toEqual([0, 0]);
  });

  it('정리: 이 파일의 모의 실행 기록만 삭제(소유자), 실제 수집 기록은 보존', async () => {
    const ids = [...new Set(created)];
    const before = await owner<{ n: number }>('select count(*)::int n from ingest_log where id = any($1::bigint[])', [ids]);
    expect(before[0]!.n).toBe(ids.length);
    const sql = neon(ownerUrl);
    await sql.transaction([sql.query('delete from ingest_log where id = any($1::bigint[])', [ids])]);
    const left = await owner<{ n: number }>('select count(*)::int n from ingest_log where id = any($1::bigint[])', [ids]);
    expect(left[0]!.n).toBe(0);
  });
});
