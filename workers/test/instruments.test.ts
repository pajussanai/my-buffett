// Phase 7-3.2 사용자 API: 공용 종목 검색·자산 연결(본인 자산만, 공용 종목은 읽기만), /portfolio·/history 자동 시세(모의 DB)
import { describe, expect, it } from 'vitest';
import { createHandler } from '../src/app';
import type { Rows, Statement } from '../src/db';
import { INSTRUMENT_SQL } from '../src/instruments';
import { SQL } from '../src/resources';
import { makeToken, req, testDeps } from './helpers';

const AST = '22222222-2222-4222-8222-222222222222';

async function call(path: string, init: RequestInit & { json?: unknown } = {}, rows?: (s: Statement[]) => Rows[]) {
  const t = testDeps();
  t.db.next = async (s) => (rows ? rows(s) : [[{ status: 'ok' }], ...s.slice(1).map(() => [])]);
  const headers = new Headers(init.headers);
  if (init.json !== undefined) headers.set('content-type', 'application/json');
  const res = await createHandler(t.deps)(
    req(path, { ...init, headers, body: init.json !== undefined ? JSON.stringify(init.json) : init.body, token: await makeToken() }),
  );
  const text = await res.text();
  return { res, body: text ? (JSON.parse(text) as Record<string, any>) : null, db: t.db };
}
const put = (instrument_id: unknown, diag: Record<string, unknown>, updated: Rows) =>
  call(`/assets/${AST}/instrument`, { method: 'PUT', json: { instrument_id } }, () => [[{}], [diag], updated]);
const okDiag = { asset: 1, instrument: 1, active: true, currency_ok: true, kind_ok: true, taken: 0 };

describe('자산 ↔ 공용 종목 연결', () => {
  it('본인 자산 연결 성공: 한 UPDATE 안에서 활성·통화·종류·중복 조건 검사, user_id·공용 종목 수정 없음', async () => {
    const r = await put('KRX:005930', okDiag, [{ asset_id: AST, instrument_id: 'KRX:005930' }]);
    expect([r.res.status, r.body]).toEqual([200, { asset_id: AST, instrument_id: 'KRX:005930' }]);
    const [begin, , link] = r.db.calls[0]!;
    expect(begin!.params[0]).toBe('uid-A');
    expect(link!.text).toMatch(/^update asset a set instrument_id = \$2 where a\.id = \$1::uuid/);
    expect(link!.text).toContain('i.is_active and i.currency = a.currency');
    expect(link!.text).toContain('not exists (select 1 from asset o where o.instrument_id = $2');
    const all = r.db.calls.flat().map((s) => s.text).join('\n');
    expect(all).not.toMatch(/user_id/);
    expect(all).not.toMatch(/(insert into|update|delete from) instrument\b/);
  });

  it('다른 사용자 자산(RLS 로 0행) → 404, 없는 종목 → 404 instrument_id', async () => {
    const other = await put('KRX:005930', { ...okDiag, asset: 0 }, []);
    expect(other.res.status).toBe(404);
    const missing = await put('KRX:999999', { ...okDiag, instrument: 0 }, []);
    expect([missing.res.status, missing.body?.field]).toEqual([404, 'instrument_id']);
  });

  it('통화 불일치·종류 불일치·비활성·이미 다른 자산에 연결(중복 연결) → 409', async () => {
    for (const [patch, field] of [
      [{ currency_ok: false }, 'currency_mismatch'],
      [{ kind_ok: false }, 'kind_mismatch'],
      [{ active: false }, 'instrument_inactive'],
      [{ taken: 1 }, 'already_linked'],
    ] as const) {
      const r = await put('KRX:005930', { ...okDiag, ...patch }, []);
      expect([r.res.status, r.body?.field], field).toEqual([409, field]);
    }
  });

  it('연결 변경·해제(null), 잘못된 종목 id 400, GET 연결 상태', async () => {
    const change = await put('KRX:069500', okDiag, [{ asset_id: AST, instrument_id: 'KRX:069500' }]);
    expect(change.body?.instrument_id).toBe('KRX:069500');
    const unlink = await put(null, okDiag, [{ asset_id: AST, instrument_id: null }]);
    expect([unlink.res.status, unlink.body?.instrument_id]).toEqual([200, null]);
    expect(unlink.db.calls[0]![2]!.params).toEqual([AST, null]);
    for (const bad of ['삼성전자', 'krx:005930', 123, '']) {
      const r = await call(`/assets/${AST}/instrument`, { method: 'PUT', json: { instrument_id: bad } });
      expect([r.res.status, r.body?.field], String(bad)).toEqual([400, 'instrument_id']);
      expect(r.db.calls).toHaveLength(0);
    }
    const got = await call(`/assets/${AST}/instrument`, {}, () => [[{}], [{ asset_id: AST, instrument_id: 'KRX:005930', id: 'KRX:005930', name: '삼성전자', kind: 'stock', currency: 'KRW', source_id: 'datagokr', source_symbol: '005930', alt_symbols: {}, is_active: true }]]);
    expect(got.body).toMatchObject({ asset_id: AST, instrument_id: 'KRX:005930', instrument: { name: '삼성전자', currency: 'KRW' } });
    const none = await call(`/assets/${AST}/instrument`, {}, () => [[{}], [{ asset_id: AST, instrument_id: null }]]);
    expect(none.body).toEqual({ asset_id: AST, instrument_id: null, instrument: null });
    expect((await call(`/assets/${AST}/instrument`, {}, () => [[{}], []])).res.status).toBe(404);
  });

  it('GET /instruments 검색: 매개변수·검증(와일드카드 문자 거부)', async () => {
    const r = await call('/instruments?q=삼성&currency=KRW&kind=stock&limit=5', {}, () => [[{}], [{ id: 'KRX:005930' }]]);
    expect(r.db.calls[0]![1]!.params).toEqual(['삼성', 'KRW', 'stock', 5]);
    expect(r.body?.items).toEqual([{ id: 'KRX:005930' }]);
    for (const qs of ['q=%25', 'currency=krw', 'kind=fund', 'limit=999']) expect((await call(`/instruments?${qs}`)).res.status, qs).toBe(400);
    expect(INSTRUMENT_SQL.search).toContain('where i.is_active');
  });
});

describe('/portfolio·/history 자동 시세', () => {
  it('/portfolio: 기존 키 그대로 + auto_prices(연결된 본인 자산만, 출처별 최신), 자산에 instrument_id', async () => {
    const r = await call('/portfolio', {}, () => [[{}], [], [{ id: AST, instrument_id: 'KRX:005930' }], [], [{ asset_id: AST, source_id: 'manual' }], [], [{ asset_id: AST, source_id: 'datagokr' }]]);
    expect(Object.keys(r.body!).sort()).toEqual(['accounts', 'assets', 'auto_prices', 'fx', 'prices', 'txns', 'txns_truncated']);
    expect(r.body?.auto_prices).toEqual([{ asset_id: AST, source_id: 'datagokr' }]);
    expect(r.body?.prices).toEqual([{ asset_id: AST, source_id: 'manual' }]);
    expect(SQL.listAssets).toContain('instrument_id');
    expect(SQL.autoLatestPrices).toContain('join instrument_price_daily p on p.instrument_id = a.instrument_id');
    expect(SQL.latestPrices).toContain('fetched_at');
  });

  it('/history: 기간 안 자동 시세(날짜별, 출처별)도 같은 트랜잭션, 한도 표시', async () => {
    const r = await call('/history?from=2026-11-01&to=2026-12-01', {}, () => [[{}], [], [], [{ id: 'manual' }], [{ asset_id: AST, price_date: '2026-11-28' }]]);
    expect(r.db.calls[0]![4]!.params).toEqual(['2026-11-01', '2026-12-01', 20000]);
    expect(r.body).toMatchObject({ auto_prices: [{ asset_id: AST, price_date: '2026-11-28' }], auto_truncated: false });
  });
});
