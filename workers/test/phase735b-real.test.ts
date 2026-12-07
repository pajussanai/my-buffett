// Phase 7-3.5 B: 국내 수집(수집 Worker Cron 경로로 따로 실행) 뒤 실제 DB 검증.
//   저장값 규칙 / 실제 응답과 저장값 일치(종목당 1회 호출) / 실제 재실행(종목당 1회 호출) / 이상치·실패 격리(모의 응답)
//   권한 / /portfolio·/history SQL·RLS(되돌리는 트랜잭션 안 mb_api 역할, 시험 자산·직접 입력 가격은 되돌림) / 모의 실행 기록 정리
// 실제 공급자 호출은 모두 4회(대조 2 + 재실행 2). 키·주소·비밀번호·UID 는 출력하지 않는다.
import { env } from 'cloudflare:test';
import { neon, Pool } from '@neondatabase/serverless';
import { describe, expect, it } from 'vitest';
import { type Db, neonDb } from '../src/db';
import { INSTRUMENT_SQL } from '../src/instruments';
import { kstDate } from '../src/ingest/normalize';
import { datagokrUrl, parseDatagokr } from '../src/ingest/providers';
import { runJob, type RunDeps } from '../src/ingest/run';
import { SQL } from '../src/resources';
import { realOn } from './real-plans';

// 명령에서 MB_REAL_TESTS=phase735b-real 와 MB_REAL_CALLS 를 직접 지정했을 때만 실행(.dev.vars 의 키만으로는 실행되지 않음, test/real-plans.ts)
const ON = realOn(env.MB_REAL_TESTS, 'phase735b-real');

const KEY_D = env.DATAGOKR_KEY;
const ingestUrl = env.INGEST_DB_URL;
const ownerUrl = env.NEON_TEST_URL;
const NOW = new Date();
const today = kstDate(NOW);
const day = (base: string, add: number) => new Date(Date.parse(base) + add * 86_400_000).toISOString().slice(0, 10);
const KR = [
  { id: 'KRX:005930', code: '005930', kind: 'stock' },
  { id: 'KRX:069500', code: '069500', kind: 'etf' },
] as const;
const KR_IDS = KR.map((k) => k.id);
const created: number[] = [];
let realCalls = 0;
const counted: RunDeps['fetch'] = (u, i) => {
  realCalls++;
  return fetch(u, i);
};

async function owner<T = Record<string, any>>(text: string, params: unknown[] = []): Promise<T[]> {
  const sql = neon(ownerUrl);
  const [rows] = await sql.transaction([sql.query(text, params)], { readOnly: true });
  return rows as T[];
}
const maxLogId = async () => Number((await owner<{ m: number }>('select coalesce(max(id), 0)::int m from ingest_log'))[0]!.m);
async function track<T>(fn: () => Promise<T>): Promise<T> {
  const before = await maxLogId();
  const r = await fn();
  created.push(...(await owner<{ id: number }>('select id::int from ingest_log where id > $1', [before])).map((x) => x.id));
  return r;
}
/** instrument@date@source → close|currency|as_of|fetched_at (행 전체 비교용) */
async function snapshot(where: string, params: unknown[] = []): Promise<Map<string, string>> {
  const rows = await owner(
    `select instrument_id || '@' || price_date::text || '@' || source_id k, close::text || '|' || currency::text || '|' || as_of::text || '|' || fetched_at::text v from instrument_price_daily where ${where}`,
    params,
  );
  return new Map(rows.map((r) => [String(r.k), String(r.v)]));
}
function deps(db: Db, fetchImpl: RunDeps['fetch']): RunDeps {
  return { db, fetch: fetchImpl, now: () => new Date(), keys: { datagokr: KEY_D }, fxCurrencies: [], sleep: async () => undefined, userAgent: 'mb-collector-dev/0.1' };
}

describe.skipIf(!ON || !KEY_D || !ingestUrl || !ownerUrl)('7-3.5 B: 국내 실제 시세 검증', () => {
  it('등록: 공식 id·종류·KRW·공급자 기호, 국내 종목은 이 둘뿐', async () => {
    const rows = await owner("select id, kind, currency::text c, source_id, source_symbol, is_active from instrument where id like 'KRX:%' order by id");
    expect(rows.map((r) => `${r.id}/${r.kind}/${r.c}/${r.source_id}:${r.source_symbol}/${r.is_active}`)).toEqual(['KRX:005930/stock/KRW/datagokr:005930/true', 'KRX:069500/etf/KRW/datagokr:069500/true']);
  });

  it('저장값 규칙: 평일·KRW·양수·미래 없음·오늘은 15:30 KST 뒤에만·(종목, 날짜) 중복 없음·출처 datagokr', async () => {
    const rows = await owner<{ id: string; d: string; c: string; cur: string; s: string; dow: number }>(
      "select instrument_id id, price_date::text d, close::text c, currency::text cur, source_id s, extract(isodow from price_date)::int dow from instrument_price_daily where instrument_id like 'KRX:%' order by 1, 2",
    );
    const closeToday = Date.parse(`${today}T06:30:00Z`);
    for (const k of KR) {
      const r = rows.filter((x) => x.id === k.id);
      console.log(JSON.stringify({ id: k.id, rows: r.length, from: r[0]?.d, to: r.at(-1)?.d, latestClose: r.at(-1)?.c }));
      expect(r.length, k.id).toBeGreaterThan(200);
    }
    expect(rows.every((x) => x.cur === 'KRW' && Number(x.c) > 0 && x.dow <= 5 && x.d <= today && x.s === 'datagokr')).toBe(true);
    expect(rows.filter((x) => x.d === today && Date.now() < closeToday)).toEqual([]);
    expect(new Set(rows.map((x) => `${x.id}@${x.d}`)).size).toBe(rows.length);
  });

  it('실제 응답과 저장값 일치(종목당 1회, 수집과 같은 1년 기간·종료일 다음 날 전달·한 페이지에 다 들어옴)', async () => {
    const from = day(today, -365);
    for (const k of KR) {
      const url = datagokrUrl(KEY_D!, k.code, from, today, k.kind);
      const u = new URL(url);
      const res = await counted(url, { headers: { 'User-Agent': 'mb-collector-dev/0.1', Accept: 'application/json' } });
      const text = await res.text();
      const body = JSON.parse(text)?.response?.body;
      const p = parseDatagokr(text, k.code, NOW);
      const api = new Map(p.quotes.map((q) => [q.date, q.close]));
      const db = new Map((await owner<{ d: string; c: string }>("select price_date::text d, close::text c from instrument_price_daily where instrument_id = $1 and source_id = 'datagokr'", [k.id])).map((r) => [r.d, r.c]));
      const mismatch = [...new Set([...api.keys(), ...db.keys()])].filter((d) => api.get(d) === undefined || db.get(d) === undefined || Number(api.get(d)) !== Number(db.get(d)));
      console.log(JSON.stringify({
        id: k.id, http: res.status, beginBasDt: u.searchParams.get('beginBasDt'), endBasDt: u.searchParams.get('endBasDt'), numOfRows: body?.numOfRows, totalCount: body?.totalCount,
        apiRows: p.quotes.length, dbRows: db.size, rejected: p.rejected.map((r) => `${r.key}:${r.reason}${r.detail ? ':' + r.detail : ''}`), mismatch: mismatch.slice(0, 10),
        apiFirst: p.quotes.map((q) => q.date).sort()[0], apiLast: p.quotes.map((q) => q.date).sort().at(-1),
      }));
      expect(res.status).toBe(200);
      expect(Number(body.totalCount)).toBeLessThanOrEqual(Number(body.numOfRows)); // 잘림 없음
      expect(p.rejected.filter((r) => r.reason !== 'incomplete')).toEqual([]);
      expect(mismatch).toEqual([]);
    }
  });

  it('실제 재실행(종목당 1회): 기존 행(값·기준 시각·수집 시각) 그대로, 행 수는 새 거래일만큼만', async () => {
    const before = await snapshot("instrument_id like 'KRX:%'");
    const others = await snapshot("instrument_id not like 'KRX:%'");
    const r = await runJob('kr', deps(neonDb(ingestUrl), counted)); // 실제 수집 실행 기록으로 남긴다
    const after = await snapshot("instrument_id like 'KRX:%'");
    const added = [...after.keys()].filter((k) => !before.has(k));
    console.log(JSON.stringify({ rerun: [r.status, r.targets, r.saved, r.rejected.map((x) => `${x.key}:${x.reason}`)], before: before.size, after: after.size, added }));
    expect(r.status).toBe('ok');
    for (const [k, v] of before) expect(after.get(k), k).toBe(v);
    const maxBefore = [...before.keys()].map((k) => k.split('@')[1]!).sort().at(-1)!;
    for (const k of added) expect(k.split('@')[1]! > maxBefore, k).toBe(true);
    expect(await snapshot("instrument_id not like 'KRX:%'")).toEqual(others); // 미국·코인 시세 그대로
  });

  it('이상치·실패 격리(모의 응답, 실제 DB): 삼성전자 최근 값을 1원으로 → 보류, KODEX 200 503 → 저장 없음', async () => {
    const before = await snapshot("instrument_id like 'KRX:%'");
    const [last] = await owner<{ d: string }>("select price_date::text d from instrument_price_daily where instrument_id = 'KRX:005930' order by price_date desc limit 1");
    const basDt = last!.d.replace(/-/g, '');
    const bad: RunDeps['fetch'] = async (u) =>
      u.includes('likeSrtnCd=005930')
        ? new Response(JSON.stringify({ response: { header: { resultCode: '00', resultMsg: 'NORMAL SERVICE.' }, body: { items: { item: [{ basDt, srtnCd: '005930', clpr: '1' }] }, totalCount: 1, numOfRows: 30 } } }))
        : new Response('busy', { status: 503 });
    const r = await track(() => runJob('kr', deps(neonDb(ingestUrl), bad)));
    console.log(JSON.stringify({ mock: [r.status, r.rejected.map((x) => `${x.key}:${x.reason}`)] }));
    expect(r.rejected.map((x) => `${x.key}:${x.reason}`).sort()).toEqual(['KRX:005930:suspicious_jump', 'KRX:069500:server']);
    expect(r.status).toBe('failed');
    expect(await snapshot("instrument_id like 'KRX:%'")).toEqual(before);
  });

  it('권한(실제 카탈로그): mb_api 공용 시세 읽기만, mb_ingest 삭제·사용자 표 없음, RLS 우회 없음', async () => {
    const check = async (role: string, table: string) =>
      (await owner<Record<string, boolean>>(`select ${['SELECT', 'INSERT', 'UPDATE', 'DELETE'].map((p) => `has_table_privilege($1, $2, '${p}') as "${p}"`).join(', ')}`, [role, table]))[0]!;
    expect(await check('mb_api', 'instrument_price_daily')).toEqual({ SELECT: true, INSERT: false, UPDATE: false, DELETE: false });
    expect(await check('mb_api', 'instrument')).toEqual({ SELECT: true, INSERT: false, UPDATE: false, DELETE: false });
    expect(await check('mb_ingest', 'instrument_price_daily')).toEqual({ SELECT: true, INSERT: true, UPDATE: true, DELETE: false });
    for (const t of ['account', 'asset', 'txn', 'price_daily']) expect(Object.values(await check('mb_ingest', t)).some(Boolean), t).toBe(false);
    const roles = await owner<{ r: string; l: boolean; b: boolean }>("select rolname r, rolcanlogin l, rolbypassrls b from pg_roles where rolname in ('mb_api','mb_ingest') order by 1");
    expect(roles.map((x) => [x.r, x.l, x.b])).toEqual([['mb_api', false, false], ['mb_ingest', true, false]]);
  });

  it('/portfolio·/history SQL·RLS: 국내 시험 자산 연결 → 실제 시세 반환, 같은 날 직접 입력 가격도 함께, 다른 사용자 문맥에서는 안 보임(되돌림)', async () => {
    const [{ uid }] = (await owner<{ uid: string }>("select uid from mb_private.app_user where status = 'active'")) as [{ uid: string }];
    const latest = await owner<{ i: string; d: string; c: string }>(
      'select distinct on (instrument_id) instrument_id i, price_date::text d, close::text c from instrument_price_daily where instrument_id = any($1) order by instrument_id, price_date desc',
      [KR_IDS],
    );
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
      for (const [key, cls, inst] of [['kr', 'kr_stock', 'KRX:005930'], ['kretf', 'kr_etf', 'KRX:069500']] as const) {
        const a = await c.query("insert into asset (name, symbol, exchange, currency, asset_class) values ($1, $2, 'E2E', 'KRW', $3) returning id::text", [`E2E-735-${key}`, `E2E735${key}`, cls]);
        ids[key] = a.rows[0].id;
        out[`link_${key}`] = (await c.query(INSTRUMENT_SQL.link, [ids[key], inst])).rows.length;
      }
      out.wrongKind = (await c.query(INSTRUMENT_SQL.link, [ids.kr, 'KRX:069500'])).rows.length; // 주식 자산 ↔ ETF 종목
      out.wrongCur = (await c.query(INSTRUMENT_SQL.link, [ids.kr, 'NASDAQ:AAPL'])).rows.length; // KRW 자산 ↔ USD 종목
      // 같은 날 직접 입력 가격(삼성전자 최신 거래일, 자동값과 다른 값) — 둘 다 내려가고 앱이 직접 입력을 고른다(Dart 확인)
      const sam = latest.find((r) => r.i === 'KRX:005930')!;
      out.manual = (await c.query(SQL.upsertManualPrice, [ids.kr, sam.d, String(Number(sam.c) + 100), 'KRW'])).rows.length;
      const mine = new Set(Object.values(ids));
      out.auto = (await c.query(SQL.autoLatestPrices)).rows.filter((r: any) => mine.has(r.asset_id));
      out.manualLatest = (await c.query(SQL.latestPrices)).rows.filter((r: any) => mine.has(r.asset_id)).map((r: any) => [r.price_date, r.close, r.source_id]);
      out.manualHist = (await c.query(SQL.priceHistory, [ids.kr, day(sam.d, -1), sam.d, 10])).rows.map((r: any) => [r.price_date, r.source_id]);
      out.hist = (await c.query(SQL.autoPriceHistory, ['2026-11-01', today, 20000])).rows.filter((r: any) => mine.has(r.asset_id)).length;
      out.instruments = (await c.query(INSTRUMENT_SQL.search, [null, null, null, 50])).rows.map((r: any) => r.id);
      out.write = await c.query("savepoint s; update instrument_price_daily set close = 1 where instrument_id = 'KRX:005930'").then(() => 'OK', (e: any) => e.code);
      await c.query('rollback to savepoint s');
      // 다른 사용자 문맥: 등록되지 않은 UID 로 시작하면 거부되거나, 시작돼도 이 자산·가격이 보이지 않아야 한다
      await c.query('savepoint o');
      out.other = await c
        .query('select mb_begin_request($1, $2, true)', ['uid-not-registered-735', Math.floor(Date.now() / 1000)])
        .then(async () => {
          const a = (await c.query(SQL.autoLatestPrices)).rows.filter((r: any) => mine.has(r.asset_id)).length;
          const m = (await c.query(SQL.latestPrices)).rows.filter((r: any) => mine.has(r.asset_id)).length;
          return `started:auto=${a},manual=${m}`;
        }, (e: any) => `rejected:${e.code}`);
      await c.query('rollback to savepoint o');
    } finally {
      await c.query('rollback').catch(() => undefined);
      c.release();
      await pool.end().catch(() => undefined);
    }
    console.log(JSON.stringify({ ...out, auto: out.auto.map((r: any) => [r.instrument_id, r.price_date, r.close, r.currency, r.source_id]) }));
    expect(out.noCtx).toBe(0);
    expect([out.link_kr, out.link_kretf, out.wrongKind, out.wrongCur]).toEqual([1, 1, 0, 0]);
    expect(out.auto.map((r: any) => [r.instrument_id, r.price_date, r.close]).sort()).toEqual(latest.map((r) => [r.i, r.d, r.c]).sort());
    expect(out.auto.every((r: any) => r.currency === 'KRW' && r.source_id === 'datagokr')).toBe(true);
    const sam = latest.find((r) => r.i === 'KRX:005930')!;
    expect(out.manual).toBe(1);
    expect(out.manualLatest.map((x: string[]) => x[2])).toEqual(['manual']);
    expect(out.manualHist.at(-1)).toEqual([sam.d, 'manual']);
    expect(out.hist).toBeGreaterThan(10);
    expect(out.instruments).toEqual(expect.arrayContaining(KR_IDS));
    expect(out.write).toBe('42501');
    expect(out.other === 'started:auto=0,manual=0' || String(out.other).startsWith('rejected:')).toBe(true);
    const [left] = await owner<{ a: number; p: number; m: number }>(
      "select (select count(*) from asset where name like 'E2E-%')::int a, (select count(*) from price_daily p join asset s on s.id = p.asset_id where s.name like 'E2E-%')::int p, " +
        "(select count(*) from pg_auth_members m join pg_roles r on r.oid = m.roleid where r.rolname = 'mb_api' and (m.set_option or m.inherit_option))::int m",
    );
    expect([left!.a, left!.p, left!.m]).toEqual([0, 0, 0]);
  });

  it('정리: 이 파일의 모의 실행 기록만 삭제(소유자), 실제 호출 수 확인', async () => {
    const ids = [...new Set(created)];
    const sql = neon(ownerUrl);
    if (ids.length) await sql.transaction([sql.query('delete from ingest_log where id = any($1::bigint[])', [ids])]);
    expect((await owner<{ n: number }>('select count(*)::int n from ingest_log where id = any($1::bigint[])', [ids]))[0]!.n).toBe(0);
    console.log(JSON.stringify({ mockLogsDeleted: ids.length, realProviderCalls: realCalls }));
    expect(realCalls).toBe(4);
  });
});
