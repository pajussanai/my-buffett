// Phase 7-1 실제 개발 DB 통합 시험 — 읽기 전용(쓰기 요청 없음). 승인된 임시 mb_api LOGIN 동안만 실행된다
// (workers/.dev.vars 가 있을 때). 실제 mb_api 연결·실제 RLS·등록된 UID 로 Workers 처리기를 그대로 실행하고,
// 기대값은 소유자 READ ONLY 트랜잭션으로 같은 표를 직접 읽어 비교한다. 토큰은 테스트 키로 서명한다.
// UID·주소·비밀번호는 출력하지 않는다.
import { env } from 'cloudflare:test';
import { neon } from '@neondatabase/serverless';
import { describe, expect, it } from 'vitest';
import { createHandler } from '../src/app';
import { neonDb } from '../src/db';
import { makeToken, req, testDeps } from './helpers';
import { realOn } from './real-plans';

// 명령에서 MB_REAL_TESTS=phase7-real 와 MB_REAL_CALLS 를 직접 지정했을 때만 실행(.dev.vars 의 키만으로는 실행되지 않음, test/real-plans.ts)
const ON = realOn(env.MB_REAL_TESTS, 'phase7-real');

const url = env.P6_DB_URL;
const uid = env.P6_UID;
const ownerUrl = env.NEON_TEST_URL;
const nowSec = () => Math.floor(Date.now() / 1000);

function handler() {
  const t = testDeps({ dbFor: (u) => neonDb(u) });
  t.deps.config = { ...t.deps.config!, allowedUids: new Set([uid]), databaseUrl: url };
  t.deps.nowSec = nowSec;
  return createHandler(t.deps);
}
const token = (sub = uid) => {
  const n = nowSec();
  return makeToken({ claims: { sub, user_id: sub, iat: n - 10, exp: n + 3000, auth_time: n - 60 } });
};
async function get(path: string, sub?: string) {
  const res = await handler()(req(path, { method: 'GET', token: await token(sub) }));
  const text = await res.text();
  return { status: res.status, body: (text ? JSON.parse(text) : null) as Record<string, any> };
}
/** 소유자 READ ONLY(기대값 계산용) */
async function owner<T = Record<string, any>>(text: string, params: unknown[] = []): Promise<T[]> {
  const sql = neon(ownerUrl);
  const [rows] = await sql.transaction([sql.query(text, params)], { readOnly: true });
  return rows as T[];
}
const num = (s: unknown) => String(s).replace(/(\.\d*?)0+$/, '$1').replace(/\.$/, '');
// 전체 기간 조회: API 최대 기간(15년) 안에서 오늘까지(개발 데이터는 모두 이 안에 있다 — 소유자 조회로 확인)
const TODAY = new Date().toISOString().slice(0, 10);
const FROM = new Date(Date.parse(TODAY) - 15 * 365 * 86_400_000).toISOString().slice(0, 10);
const WIDE = `from=${FROM}&to=${TODAY}`;
const PATHS = ['/prices/history', '/fx/history', '/sources', '/history', '/prices/latest', '/fx/latest'];

describe.skipIf(!ON || !url || !uid || !ownerUrl)('Phase 7-1 실제 개발 DB 이력 API(읽기 전용)', () => {
  it('1. 인증: 토큰 없음 401, 허용 목록 밖 UID 403 — 6개 API 모두', async () => {
    for (const p of PATHS) {
      expect((await handler()(req(p))).status, p).toBe(401);
      expect((await get(p, 'someone-else-uid')).status, p).toBe(403);
    }
  });

  it('2. 정상 사용자: 6개 API 모두 200', async () => {
    for (const p of PATHS) expect((await get(p)).status, p).toBe(200);
  });

  it('3. 가격 이력 = 소유자가 본 그 사용자의 price_daily(전 기간), 값·날짜·출처·as_of 일치', async () => {
    const mine = await owner(
      "select asset_id::text a, price_date::text d, close::text c, source_id s, as_of from price_daily p " +
        "where user_id = (select uid from mb_private.app_user where status = 'active') order by price_date, asset_id",
    );
    const all = await owner<{ n: number }>('select count(*)::int n from price_daily');
    const outside = await owner<{ n: number }>('select count(*)::int n from price_daily where price_date not between $1::date and $2::date', [FROM, TODAY]);
    expect(outside[0]!.n).toBe(0); // 조회 창 밖 데이터가 있으면 이 비교가 성립하지 않으므로 먼저 확인
    const r = await get(`/prices/history?${WIDE}`);
    expect(r.body.items).toHaveLength(mine.length);
    expect(r.body.truncated).toBe(false);
    r.body.items.forEach((it: any, i: number) => {
      expect([it.asset_id, it.price_date, num(it.close), it.source_id]).toEqual([mine[i]!.a, mine[i]!.d, num(mine[i]!.c), mine[i]!.s]);
      expect(Date.parse(it.as_of)).toBe(new Date(mine[i]!.as_of).getTime());
    });
    // 다른 사용자 행이 있다면 보이지 않아야 한다(현재 1인 DB 라 전체 = 본인 — 아래 RLS 직접 시험으로 보강)
    expect(r.body.items.length).toBeLessThanOrEqual(all[0]!.n);
  });

  it('3-1. RLS 직접 확인(mb_api 연결): 컨텍스트 없음·미등록 UID → 가격 0행, 등록 UID → 전체', async () => {
    const sql = neon(url);
    const count = 'select count(*)::int n from price_daily';
    const [none] = await sql.transaction([sql.query(count)], { readOnly: true });
    const [, other] = await sql.transaction([sql.query('select mb_begin_request($1, $2, false)', ['e2e-not-registered', nowSec()]), sql.query(count)], {
      readOnly: true,
    });
    const [, me] = await sql.transaction([sql.query('select mb_begin_request($1, $2, true)', [uid, nowSec()]), sql.query(count)], { readOnly: true });
    const total = await owner<{ n: number }>(count);
    expect((none as any[])[0].n).toBe(0);
    expect((other as any[])[0].n).toBe(0);
    expect((me as any[])[0].n).toBe(total[0]!.n);
    // 공용 표는 컨텍스트 없이도 읽힌다(사용자 정보 없음)
    const [src] = await sql.transaction([sql.query('select count(*)::int n from data_source')], { readOnly: true });
    expect((src as any[])[0].n).toBeGreaterThan(0);
  });

  it('4. 환율·출처: 공용 표 그대로(소유자 조회와 일치)', async () => {
    const src = await owner('select id, name, kind, url, terms_note from data_source order by id');
    expect((await get('/sources')).body.items).toEqual(src);
    const fx = await owner("select base, rate_date::text d, rate::text r from fx_daily where quote = 'KRW' order by rate_date, base");
    const r = await get(`/fx/history?${WIDE}`);
    expect(r.body.items.map((x: any) => [x.base, x.rate_date, num(x.rate)])).toEqual(fx.map((x) => [x.base, x.d, num(x.r)]));
  });

  it('5. 기간: from·to 는 양 끝 포함, 범위 밖이면 빈 목록', async () => {
    const latest = (await get('/prices/latest')).body.items as any[];
    if (latest.length === 0) return; // 가격이 없으면 9번에서 확인
    const d = latest[0].price_date as string;
    const a = latest[0].asset_id as string;
    const next = new Date(Date.parse(d) + 86_400_000).toISOString().slice(0, 10);
    const prev = new Date(Date.parse(d) - 86_400_000).toISOString().slice(0, 10);
    const on = await get(`/prices/history?asset_id=${a}&from=${d}&to=${d}`);
    expect(on.body.items.map((x: any) => x.price_date)).toEqual([d]);
    expect([on.body.from, on.body.to, on.body.asset_id]).toEqual([d, d, a]);
    expect((await get(`/prices/history?asset_id=${a}&from=${next}&to=${next}`)).body.items).toEqual([]);
    expect((await get(`/prices/history?asset_id=${a}&from=${FROM}&to=${prev}`)).body.items).toEqual([]);
    // 없는 자산(형식은 UUID) → 빈 목록(다른 사용자 자산이어도 같은 결과)
    expect((await get(`/prices/history?asset_id=00000000-0000-4000-8000-000000000000&${WIDE}`)).body.items).toEqual([]);
  });

  it('6. 한도: limit 개수만 반환하고 도달하면 truncated=true', async () => {
    const n = (await get(`/prices/history?${WIDE}`)).body.items.length as number;
    if (n === 0) return;
    const one = await get('/prices/history?${WIDE}&limit=1');
    expect([one.body.items.length, one.body.truncated]).toEqual([1, true]);
    const more = await get(`/prices/history?${WIDE}&limit=${n + 1}`);
    expect([more.body.items.length, more.body.truncated]).toEqual([n, false]);
  });

  it('7. /history 묶음 = 개별 API(가격·환율·출처), 기본 기간은 오늘까지 3년', async () => {
    const q = WIDE;
    const h = (await get(`/history?${q}`)).body;
    expect(h.prices).toEqual((await get(`/prices/history?${q}`)).body.items);
    expect(h.fx).toEqual((await get(`/fx/history?${q}`)).body.items);
    expect(h.sources).toEqual((await get('/sources')).body.items);
    expect([h.prices_truncated, h.fx_truncated]).toEqual([false, false]);
    const def = (await get('/history')).body;
    const today = new Date().toISOString().slice(0, 10);
    expect(def.to).toBe(today);
    expect(def.from).toBe(new Date(Date.parse(today) - 3 * 365 * 86_400_000).toISOString().slice(0, 10));
  });

  it('8. as_of: 최근 시세의 as_of 가 DB 값과 같고, 이력의 같은 행과도 같다', async () => {
    const latest = (await get('/prices/latest')).body.items as any[];
    const db = await owner('select distinct on (asset_id) asset_id::text a, price_date::text d, as_of from price_daily order by asset_id, price_date desc, fetched_at desc');
    expect(latest.map((x) => [x.asset_id, x.price_date, Date.parse(x.as_of)])).toEqual(db.map((x) => [x.a, x.d, new Date(x.as_of).getTime()]));
    const hist = (await get(`/prices/history?${WIDE}`)).body.items as any[];
    for (const l of latest) expect(hist.find((x) => x.asset_id === l.asset_id && x.price_date === l.price_date)?.as_of).toBe(l.as_of);
    for (const f of (await get('/fx/latest')).body.items as any[]) expect(Number.isNaN(Date.parse(f.as_of))).toBe(false);
  });

  it('9. 데이터 없음: 없는 통화·기간은 빈 목록(오류 아님), truncated=false', async () => {
    const fxCount = (await owner<{ n: number }>("select count(*)::int n from fx_daily where base = 'USD'"))[0]!.n;
    const usd = await get(`/fx/history?currency=USD&${WIDE}`);
    expect([usd.status, usd.body.items.length, usd.body.truncated, usd.body.currency]).toEqual([200, fxCount, false, 'USD']);
    const empty = await get('/history?from=1971-01-01&to=1971-12-31');
    expect([empty.body.prices, empty.body.fx, empty.body.prices_truncated]).toEqual([[], [], false]);
    expect(empty.body.sources.length).toBeGreaterThan(0);
  });

  it('10. 잘못된 날짜·기간·한도·통화 → 400(필드)', async () => {
    for (const [p, field] of [
      ['/prices/history?from=2026-13-01', 'from'],
      ['/prices/history?to=2026-02-30', 'to'],
      ['/history?from=2026-12-02&to=2026-12-01', 'from'],
      ['/history?from=1990-01-01&to=2026-12-01', 'from'],
      ['/prices/history?limit=0', 'limit'],
      ['/prices/history?limit=20001', 'limit'],
      ['/prices/history?limit=1.5', 'limit'],
      ['/prices/history?asset_id=abc', 'asset_id'],
      ['/fx/history?currency=KRW', 'currency'],
      ['/fx/history?currency=usd', 'currency'],
    ] as const) {
      const r = await get(p);
      expect([r.status, r.body.error, r.body.field], p).toEqual([400, 'invalid_input', field]);
    }
  });
});
