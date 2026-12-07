// 계좌·자산·거래·시세 API: 인증·검증·SQL 매개변수·오류 매핑(가짜 DB)
import { describe, expect, it } from 'vitest';
import { createHandler } from '../src/app';
import type { Rows, Statement } from '../src/db';
import { firstNegative } from '../src/holdings';
import { makeToken, req, testDeps } from './helpers';

const ACC = '11111111-1111-4111-8111-111111111111';
const AST = '22222222-2222-4222-8222-222222222222';
const TXN = '33333333-3333-4333-8333-333333333333';

async function call(path: string, init: RequestInit & { json?: unknown; noToken?: boolean } = {}, rows?: (s: Statement[]) => Rows[]) {
  const t = testDeps({ allowedOrigins: new Set(['http://localhost:5180']) });
  t.db.next = async (s) => (rows ? rows(s) : [[{ status: 'ok' }], ...s.slice(1).map(() => [{ id: 'x' }])]);
  const headers = new Headers(init.headers);
  if (init.json !== undefined) headers.set('content-type', 'application/json');
  const r = req(path, {
    ...init,
    headers,
    body: init.json !== undefined ? JSON.stringify(init.json) : init.body,
    token: init.noToken ? undefined : await makeToken(),
  });
  const res = await createHandler(t.deps)(r);
  const text = await res.text();
  return { res, body: text ? (JSON.parse(text) as Record<string, unknown>) : null, db: t.db };
}

const account = { name: '키움 일반', institution: '키움증권', account_type: 'brokerage' };
const buy = { account_id: ACC, asset_id: AST, txn_type: 'buy', trade_date: '2026-11-02', quantity: '10', price: '70000', currency: 'KRW', fee: '150' };

describe('인증·라우팅', () => {
  it('토큰 없이 모든 데이터 API → 401, DB 0회', async () => {
    for (const [path, method] of [['/portfolio', 'GET'], ['/accounts', 'GET'], ['/accounts', 'POST'], ['/txns', 'GET'], [`/txns/${TXN}`, 'DELETE'], ['/prices', 'PUT']] as const) {
      const { res, db } = await call(path, { method, noToken: true, json: method === 'GET' || method === 'DELETE' ? undefined : account });
      expect(res.status, `${method} ${path}`).toBe(401);
      expect(db.calls).toHaveLength(0);
    }
  });

  it('없는 경로 404, 허용되지 않은 메서드 405(+Allow), 사전 요청은 경로의 메서드 목록', async () => {
    expect((await call('/accounts/x/y')).res.status).toBe(404);
    const m = await call(`/txns/${TXN}`, { method: 'GET' });
    expect([m.res.status, m.res.headers.get('allow')]).toEqual([405, 'PUT, DELETE, OPTIONS']);
    const pre = await call(`/txns/${TXN}`, { method: 'OPTIONS', noToken: true, headers: { origin: 'http://localhost:5180' } });
    expect([pre.res.status, pre.res.headers.get('access-control-allow-methods')]).toEqual([204, 'PUT, DELETE, OPTIONS']);
    expect(pre.db.calls).toHaveLength(0);
  });

  it('경로의 id 가 UUID 가 아니면 400, DB 0회', async () => {
    const { res, body, db } = await call('/accounts/not-a-uuid', { method: 'DELETE' });
    expect([res.status, body]).toEqual([400, { error: 'invalid_input', field: 'id' }]);
    expect(db.calls).toHaveLength(0);
  });
});

describe('계좌', () => {
  it('POST /accounts → 201, [mb_begin_request, insert], 본문의 user_id 는 무시', async () => {
    const { res, db } = await call('/accounts', { method: 'POST', json: { ...account, user_id: 'uid-B', memo: ' 메모 ' } }, (s) => [
      [{ status: 'ok' }],
      [{ id: ACC, name: account.name }],
    ]);
    expect(res.status).toBe(201);
    const [begin, insert] = db.calls[0]!;
    expect(begin!.params[0]).toBe('uid-A');
    expect(insert!.text).toMatch(/^insert into account \(name, institution, account_type, base_currency, fractional_allowed, is_active, memo\)/);
    expect(insert!.params).toEqual(['키움 일반', '키움증권', 'brokerage', 'KRW', false, true, '메모']);
    expect(JSON.stringify(db.calls)).not.toContain('uid-B');
    expect(insert!.text).not.toContain('user_id');
  });

  it('검증: 이름 없음·잘못된 유형·통화 형식·불리언 아님 → 400(필드), DB 0회', async () => {
    for (const [patch, field] of [
      [{ name: '' }, 'name'],
      [{ account_type: 'savings' }, 'account_type'],
      [{ base_currency: 'krw' }, 'base_currency'],
      [{ is_active: 'yes' }, 'is_active'],
      [{ memo: 'x'.repeat(501) }, 'memo'],
    ] as const) {
      const { res, body, db } = await call('/accounts', { method: 'POST', json: { ...account, ...patch } });
      expect([res.status, body?.field], field).toEqual([400, field]);
      expect(db.calls).toHaveLength(0);
    }
  });

  it('PUT 대상 없음(다른 사용자 계좌 포함: RLS 로 0행) → 404', async () => {
    const { res } = await call(`/accounts/${ACC}`, { method: 'PUT', json: account }, () => [[{ status: 'ok' }], []]);
    expect(res.status).toBe(404);
  });

  it('DELETE 시 거래가 참조 중(23503, ON DELETE RESTRICT 는 23001) → 409 in_use', async () => {
    for (const code of ['23503', '23001']) {
      const { res, body } = await call(`/accounts/${ACC}`, { method: 'DELETE' }, () => {
        throw Object.assign(new Error('fk'), { code, constraint: 'txn_account_owner_fk' });
      });
      expect([res.status, body], code).toEqual([409, { error: 'conflict', field: 'in_use' }]);
    }
  });
});

describe('자산', () => {
  it('meta 는 country·memo·default_account_id 만 저장, 코인은 기본 소수 8자리', async () => {
    const { res, db } = await call('/assets', {
      method: 'POST',
      json: { name: '비트코인', symbol: 'BTC', exchange: 'UPBIT', currency: 'KRW', asset_class: 'crypto', meta: { country: 'KR', memo: '장기', default_account_id: ACC, evil: 'x', user_id: 'uid-B' } },
    }, () => [[{ status: 'ok' }], [{ id: AST }]]);
    expect(res.status).toBe(201);
    const p = db.calls[0]![1]!.params;
    expect(p.slice(0, 7)).toEqual(['비트코인', 'BTC', 'UPBIT', 'KRW', 'crypto', 8, false]);
    expect(JSON.parse(p[7] as string)).toEqual({ country: 'KR', memo: '장기', default_account_id: ACC });
  });

  it('중복 종목(23505) → 409 duplicate / 잘못된 자산 유형·meta → 400', async () => {
    const dup = await call('/assets', { method: 'POST', json: { name: 'A', currency: 'KRW', asset_class: 'kr_stock' } }, () => {
      throw Object.assign(new Error('dup'), { code: '23505' });
    });
    expect([dup.res.status, dup.body]).toEqual([409, { error: 'conflict', field: 'duplicate' }]);
    expect((await call('/assets', { method: 'POST', json: { name: 'A', currency: 'KRW', asset_class: 'stock' } })).body?.field).toBe('asset_class');
    expect((await call('/assets', { method: 'POST', json: { name: 'A', currency: 'KRW', asset_class: 'bond', meta: [1] } })).body?.field).toBe('meta');
  });
});

describe('거래', () => {
  it('POST /txns 매수 → 매개변수 17개(원화는 환율 없음), user_id 무시', async () => {
    const { res, db } = await call('/txns', { method: 'POST', json: { ...buy, user_id: 'uid-B', fx_rate: '1300' } }, () => [[{ status: 'ok' }], [{ id: TXN }]]);
    expect(res.status).toBe(201);
    expect(db.calls[0]![1]!.params).toEqual([ACC, AST, 'buy', '2026-11-02', null, '10', '70000', 'KRW', null, '150', '0', null, 'none', null, null, null, null]);
    expect(JSON.stringify(db.calls)).not.toContain('uid-B');
  });

  it('유형별 필수 항목·금액 검증 → 400(필드), DB 0회', async () => {
    const cases: [Record<string, unknown>, string][] = [
      [{ ...buy, quantity: undefined }, 'quantity'],
      [{ ...buy, quantity: '0' }, 'quantity'],
      [{ ...buy, price: '-1' }, 'price'],
      [{ ...buy, price: '1e5' }, 'price'],
      [{ ...buy, asset_id: undefined }, 'asset_id'],
      [{ ...buy, account_id: 'x' }, 'account_id'],
      [{ ...buy, trade_date: '2026-02-30' }, 'trade_date'],
      [{ ...buy, settle_date: '2026-11-01' }, 'settle_date'],
      [{ ...buy, fee: '-5' }, 'fee'],
      [{ ...buy, txn_type: 'gift' }, 'txn_type'],
      [{ ...buy, currency: 'USD' }, 'fx_rate'],
      [{ ...buy, currency: 'USD', fx_rate: '1350' }, 'fx_rate_kind'],
      [{ account_id: ACC, txn_type: 'deposit', trade_date: '2026-11-01', currency: 'KRW' }, 'gross_amount'],
      [{ account_id: ACC, txn_type: 'deposit', trade_date: '2026-11-01', currency: 'KRW', gross_amount: '0' }, 'gross_amount'],
      [{ account_id: ACC, txn_type: 'fx_exchange', trade_date: '2026-11-01', currency: 'KRW', gross_amount: '1300000', counter_currency: 'KRW', counter_amount: '1000' }, 'counter_currency'],
      [{ account_id: ACC, txn_type: 'fx_exchange', trade_date: '2026-11-01', currency: 'KRW', gross_amount: '1300000', counter_currency: 'USD' }, 'counter_amount'],
    ];
    for (const [json, field] of cases) {
      const { res, body, db } = await call('/txns', { method: 'POST', json });
      expect([res.status, body?.field], field).toEqual([400, field]);
      expect(db.calls).toHaveLength(0);
    }
  });

  it('외화 매수(환율·환율 종류) / 환전(상대 통화·금액) 매개변수', async () => {
    const usd = await call('/txns', { method: 'POST', json: { ...buy, currency: 'USD', price: '150.25', fx_rate: '1350.5', fx_rate_kind: 'actual' } }, () => [[{}], [{ id: TXN }]]);
    expect(usd.db.calls[0]![1]!.params.slice(11, 13)).toEqual(['1350.5', 'actual']);
    const fx = await call('/txns', {
      method: 'POST',
      json: { account_id: ACC, txn_type: 'fx_exchange', trade_date: '2026-11-01', currency: 'KRW', gross_amount: '1350000', counter_currency: 'USD', counter_amount: '1000' },
    }, () => [[{}], [{ id: TXN }]]);
    expect(fx.res.status).toBe(201);
    expect(fx.db.calls[0]![1]!.params.slice(13, 15)).toEqual(['USD', '1000']);
  });

  it('다른 사용자의 계좌·자산 참조(복합 외래키 23503) → 400 reference', async () => {
    const { res, body } = await call('/txns', { method: 'POST', json: buy }, () => {
      throw Object.assign(new Error('fk'), { code: '23503', constraint: 'txn_account_owner_fk' });
    });
    expect([res.status, body]).toEqual([400, { error: 'invalid_input', field: 'reference' }]);
  });

  it('PUT /txns/:id(전체 교체), DELETE 는 삭제 표시(deleted_at), 대상 없으면 404', async () => {
    const lastWrite = (calls: Statement[][]) => calls.at(-1)![1]!;
    const put = await call(`/txns/${TXN}`, { method: 'PUT', json: buy }, () => [[{}], [{ id: TXN }]]);
    expect(put.res.status).toBe(200);
    expect(put.db.calls[0]![1]!.text).toMatch(/^select account_id/); // 수정 대상 확인
    expect(lastWrite(put.db.calls).params[0]).toBe(TXN);
    expect(lastWrite(put.db.calls).text).toContain('and deleted_at is null');
    const del = await call(`/txns/${TXN}`, { method: 'DELETE' }, () => [[{}], [{ id: TXN }]]);
    expect(del.body).toEqual({ deleted: TXN });
    expect(lastWrite(del.db.calls).text).toMatch(/^update txn set deleted_at = now\(\)/);
    expect((await call(`/txns/${TXN}`, { method: 'DELETE' }, () => [[{}], []])).res.status).toBe(404);
  });

  it('GET /txns 필터·한도 검증', async () => {
    const ok = await call(`/txns?account_id=${ACC}&limit=50`, {}, () => [[{}], []]);
    expect(ok.db.calls[0]![1]!.params).toEqual([ACC, null, 50]);
    expect((await call('/txns?asset_id=bad')).body).toEqual({ error: 'invalid_input', field: 'asset_id' });
    expect((await call('/txns?limit=99999')).body).toEqual({ error: 'invalid_input', field: 'limit' });
  });
});

describe('보유 수량 정합성(서버)', () => {
  const pos = (id: string, txn_type: string, trade_date: string, quantity: string | null, split_ratio: string | null = null, created_at = `${trade_date} 01:00:00+00`) =>
    ({ id, txn_type, trade_date, created_at, quantity, split_ratio });
  const held = [pos('b1', 'buy', '2026-11-01', '10'), pos('s1', 'sell', '2026-11-05', '4')]; // 보유 6

  it('firstNegative: 시간순·분할·소수 18자리', () => {
    expect(firstNegative(held)).toBeNull();
    expect(firstNegative([...held, pos('s2', 'sell', '2026-11-06', '6.000000000000000001')])).toBe('s2');
    expect(firstNegative([pos('s0', 'sell', '2026-10-01', '1'), ...held])).toBe('s0'); // 매수 전 매도
    expect(firstNegative([...held, pos('sp', 'split', '2026-11-06', null, '2'), pos('s3', 'sell', '2026-11-07', '12')])).toBeNull();
    expect(firstNegative([pos('c', 'buy', '2026-11-01', '0.12345678'), pos('d', 'sell', '2026-11-02', '0.12345678')])).toBeNull();
  });

  it('매도가 보유(6)를 넘으면 409 insufficient_holdings, 쓰기 없음 / 이하면 저장', async () => {
    const sell = { ...buy, txn_type: 'sell', quantity: '7', price: '80000' };
    const over = await call('/txns', { method: 'POST', json: sell }, () => [[{}], held]);
    expect([over.res.status, over.body]).toEqual([409, { error: 'conflict', field: 'insufficient_holdings' }]);
    expect(over.db.calls).toHaveLength(1);
    expect(over.db.calls[0]![1]!.params).toEqual([ACC, AST, ['buy', 'sell', 'opening_balance', 'transfer_in', 'transfer_out', 'split']]);
    const ok = await call('/txns', { method: 'POST', json: { ...sell, quantity: '6' } }, (s) =>
      s[1]!.text.startsWith('select id') ? [[{}], held] : [[{}], [{ id: TXN }]]);
    expect(ok.res.status).toBe(201);
    expect(ok.db.calls).toHaveLength(2);
  });

  it('매수 삭제로 이후 매도가 보유를 넘게 되면 409 / 매수 수량을 줄이는 수정도 409', async () => {
    const respond = (s: Statement[]) =>
      s[1]!.text.startsWith('select account_id')
        ? [[{}], [{ account_id: ACC, asset_id: AST, txn_type: 'buy', created_at: '2026-11-01 01:00:00+00' }]]
        : s[1]!.text.startsWith('select id')
          ? [[{}], held.map((r) => (r.id === 'b1' ? { ...r, id: TXN } : r))]
          : [[{}], [{ id: TXN }]];
    const del = await call(`/txns/${TXN}`, { method: 'DELETE' }, respond);
    expect([del.res.status, del.body?.field]).toEqual([409, 'insufficient_holdings']);
    const shrink = await call(`/txns/${TXN}`, { method: 'PUT', json: { ...buy, quantity: '3', trade_date: '2026-11-01' } }, respond);
    expect([shrink.res.status, shrink.body?.field]).toEqual([409, 'insufficient_holdings']);
    const fine = await call(`/txns/${TXN}`, { method: 'PUT', json: { ...buy, quantity: '4', trade_date: '2026-11-01' } }, respond);
    expect(fine.res.status).toBe(200);
  });
});

describe('본문·시세·일괄 조회', () => {
  it('본문: JSON 아님·content-type 없음·배열·32KB 초과 → 400 body', async () => {
    expect((await call('/accounts', { method: 'POST', body: '{bad', headers: { 'content-type': 'application/json' } })).body).toEqual({ error: 'invalid_input', field: 'body' });
    expect((await call('/accounts', { method: 'POST', body: JSON.stringify(account) })).body?.field).toBe('body');
    expect((await call('/accounts', { method: 'POST', json: [account] })).body?.field).toBe('body');
    expect((await call('/accounts', { method: 'POST', json: { ...account, memo: 'x'.repeat(40000) } })).body?.field).toBe('body');
  });

  it('PUT /prices(수동 시세): manual 출처 행이 없으면(0006 미적용) 409 price_source_missing', async () => {
    const json = { asset_id: AST, price_date: '2026-11-30', close: '71200', currency: 'KRW' };
    const ok = await call('/prices', { method: 'PUT', json }, () => [[{}], [{ asset_id: AST }]]);
    expect(ok.db.calls[0]![1]!.params).toEqual([AST, '2026-11-30', '71200', 'KRW']);
    const missing = await call('/prices', { method: 'PUT', json }, () => {
      throw Object.assign(new Error('fk'), { code: '23503', constraint: 'price_daily_source_id_fkey' });
    });
    expect([missing.res.status, missing.body]).toEqual([409, { error: 'conflict', field: 'price_source_missing' }]);
    expect((await call('/prices', { method: 'PUT', json: { ...json, close: '0' } })).body?.field).toBe('close');
  });

  it('GET /portfolio: 한 트랜잭션에 계좌·자산·거래·최근 시세·최근 환율', async () => {
    const { res, body, db } = await call('/portfolio', {}, () => [[{}], [{ id: ACC }], [{ id: AST }], [{ id: TXN }], [], [{ base: 'USD' }], []]);
    expect(res.status).toBe(200);
    expect(db.calls).toHaveLength(1);
    // Phase 7-3.2: 연결된 자동 시세(auto_prices) 조회가 같은 트랜잭션에 추가됨(기존 키는 그대로)
    expect(db.calls[0]!.map((s) => s.text.split(' ')[0])).toEqual(['select', 'select', 'select', 'select', 'select', 'select', 'select']);
    expect(body).toEqual({ accounts: [{ id: ACC }], assets: [{ id: AST }], txns: [{ id: TXN }], prices: [], fx: [{ base: 'USD' }], auto_prices: [], txns_truncated: false });
  });
});

describe('가격·환율 이력(Phase 7-1)', () => {
  it('토큰 없이 401, DB 0회', async () => {
    for (const path of ['/prices/history', '/fx/history', '/sources', '/history']) {
      const { res, db } = await call(path, { noToken: true });
      expect(res.status, path).toBe(401);
      expect(db.calls).toHaveLength(0);
    }
  });

  it('GET /prices/history: 자산·기간·한도 매개변수, 사용자 컨텍스트 안에서 조회', async () => {
    const rows = [{ asset_id: AST, price_date: '2026-11-02', close: '70000', source_id: 'manual' }];
    const { res, body, db } = await call(`/prices/history?asset_id=${AST}&from=2026-01-01&to=2026-11-30&limit=2`, {}, () => [[{}], rows]);
    expect(res.status).toBe(200);
    const [begin, sel] = db.calls[0]!;
    expect(begin!.params[0]).toBe('uid-A');
    expect(sel!.text).toContain('from price_daily');
    expect(sel!.params).toEqual([AST, '2026-01-01', '2026-11-30', 2]);
    expect(body).toEqual({ asset_id: AST, from: '2026-01-01', to: '2026-11-30', items: rows, truncated: false });
  });

  it('GET /fx/history: 통화 필수 형식, KRW 거부, 한도 도달 시 truncated', async () => {
    const { body, db } = await call('/fx/history?currency=USD&from=2026-11-01&to=2026-11-02&limit=1', {}, () => [[{}], [{ base: 'USD' }]]);
    expect(db.calls[0]![1]!.params).toEqual(['USD', '2026-11-01', '2026-11-02', 1]);
    expect(body?.truncated).toBe(true);
    for (const [qs, field] of [
      ['currency=usd', 'currency'],
      ['currency=KRW', 'currency'],
      ['from=2026-12-02&to=2026-12-01', 'from'],
      ['from=2000-01-01&to=2026-12-01', 'from'],
      ['to=2026-02-30', 'to'],
      ['limit=0', 'limit'],
      ['limit=20001', 'limit'],
    ] as const) {
      const r = await call(`/fx/history?${qs}`);
      expect([r.res.status, r.body?.field], qs).toEqual([400, field]);
      expect(r.db.calls).toHaveLength(0);
    }
    expect((await call('/prices/history?asset_id=nope')).body?.field).toBe('asset_id');
  });

  it('GET /history: 가격·환율·출처를 한 트랜잭션으로, 기본 기간은 오늘까지 3년', async () => {
    const { res, body, db } = await call('/history', {}, () => [[{}], [{ asset_id: AST }], [], [{ id: 'manual' }]]);
    expect(res.status).toBe(200);
    expect(db.calls).toHaveLength(1);
    const [, p, f, s] = db.calls[0]!;
    expect(p!.params[0]).toBeNull();
    expect(f!.params[0]).toBeNull();
    expect(s!.text).toContain('from data_source');
    const to = new Date().toISOString().slice(0, 10);
    expect(p!.params[2]).toBe(to);
    expect(body).toMatchObject({ to, prices: [{ asset_id: AST }], fx: [], sources: [{ id: 'manual' }], prices_truncated: false, fx_truncated: false });
  });
});
