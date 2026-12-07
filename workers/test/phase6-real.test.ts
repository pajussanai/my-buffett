// Phase 6 실제 개발 DB 통합 시험(승인된 임시 mb_api LOGIN 동안만 실행된다: workers/.dev.vars 가 있을 때).
// 실제 mb_api 연결·실제 RLS·등록된 UID 로 Workers 처리기를 그대로 실행한다. 토큰은 테스트 키로 서명(실제 Firebase
// 서명 검증은 Phase 5-3 에서 실제 토큰으로 확인). 시험 데이터 이름은 모두 'E2E-TEST' 로 시작하고, 정리는 소유자
// 정리 스크립트(scripts/e2e-data-cleanup.mjs)가 그 이름의 계좌·자산에 딸린 행만 지운다. UID·주소는 출력하지 않는다.
import { env } from 'cloudflare:test';
import { describe, expect, it } from 'vitest';
import { createHandler } from '../src/app';
import { neonDb } from '../src/db';
import { makeToken, req, testDeps } from './helpers';
import { realOn } from './real-plans';

// 명령에서 MB_REAL_TESTS=phase6-real 와 MB_REAL_CALLS 를 직접 지정했을 때만 실행(.dev.vars 의 키만으로는 실행되지 않음, test/real-plans.ts)
const ON = realOn(env.MB_REAL_TESTS, 'phase6-real');

const url = env.P6_DB_URL;
const uid = env.P6_UID;
const RUN = new Date().toISOString().slice(0, 19).replace(/[-:T]/g, '');
const nowSec = () => Math.floor(Date.now() / 1000);

function handler() {
  const t = testDeps({ dbFor: (u) => neonDb(u) });
  t.deps.config = { ...t.deps.config!, allowedUids: new Set([uid]), databaseUrl: url };
  t.deps.nowSec = nowSec;
  return { h: createHandler(t.deps), log: t.log };
}
const token = (sub = uid) => {
  const n = nowSec();
  return makeToken({ claims: { sub, user_id: sub, iat: n - 10, exp: n + 3000, auth_time: n - 60 } });
};
async function api(method: string, path: string, json?: unknown, sub?: string) {
  const { h } = handler();
  const headers: Record<string, string> = json === undefined ? {} : { 'content-type': 'application/json' };
  const res = await h(req(path, { method, headers, body: json === undefined ? undefined : JSON.stringify(json), token: await token(sub) }));
  const text = await res.text();
  return { status: res.status, body: (text ? JSON.parse(text) : null) as Record<string, any> };
}
/** 숫자 문자열 비교(DB numeric(38,18) 은 뒤에 0 이 붙는다) */
const num = (s: unknown) => String(s).replace(/(\.\d*?)0+$/, '$1').replace(/\.$/, '');

const ids: Record<string, string> = {};

describe.skipIf(!ON || !url || !uid)('Phase 6 실제 개발 DB API 통합', () => {
  it('인증: 토큰 없음 401, 허용 목록 밖 UID 403(DB 호출 전)', async () => {
    const { h } = handler();
    expect((await h(req('/portfolio'))).status).toBe(401);
    expect((await api('GET', '/portfolio', undefined, 'someone-else-uid')).status).toBe(403);
  });

  it('계좌·자산 등록(본문의 user_id 무시), 중복 종목 409', async () => {
    const acc = await api('POST', '/accounts', { name: `E2E-TEST 계좌 ${RUN}`, institution: 'E2E-TEST', account_type: 'brokerage', user_id: 'someone-else-uid' });
    expect(acc.status).toBe(201);
    expect(acc.body.item.user_id).toBeUndefined();
    ids.acc = acc.body.item.id;
    const mk = async (key: string, body: Record<string, unknown>) => {
      const r = await api('POST', '/assets', { ...body, name: `E2E-TEST ${body.name} ${RUN}`, symbol: `E2E${RUN}${key}`, meta: { memo: 'E2E-TEST', default_account_id: ids.acc } });
      expect(r.status, key).toBe(201);
      ids[key] = r.body.item.id;
    };
    await mk('kr', { name: '국내주식', currency: 'KRW', asset_class: 'kr_stock', exchange: 'KRX' });
    await mk('us', { name: '해외주식', currency: 'USD', asset_class: 'global_stock', exchange: 'NASDAQ' });
    await mk('coin', { name: '코인', currency: 'KRW', asset_class: 'crypto', exchange: 'UPBIT' });
    await mk('del', { name: '삭제시험', currency: 'KRW', asset_class: 'kr_stock' });
    const dup = await api('POST', '/assets', { name: 'E2E-TEST 중복', symbol: `E2E${RUN}kr`, exchange: 'KRX', currency: 'KRW', asset_class: 'kr_stock' });
    expect([dup.status, dup.body.field]).toEqual([409, 'duplicate']);
  });

  it('거래 입력: 엔진 단위 시험과 같은 시나리오 + 외화·소수 정밀도', async () => {
    const T = (body: Record<string, unknown>) => api('POST', '/txns', { account_id: ids.acc, currency: 'KRW', ...body });
    const steps: Record<string, unknown>[] = [
      { txn_type: 'deposit', trade_date: '2026-01-02', gross_amount: '1000000', memo: 'E2E-TEST' },
      { txn_type: 'buy', trade_date: '2026-01-03', asset_id: ids.kr, quantity: '10', price: '10000', fee: '100' },
      { txn_type: 'buy', trade_date: '2026-01-04', asset_id: ids.kr, quantity: '10', price: '12000', fee: '120' },
      { txn_type: 'sell', trade_date: '2026-01-05', asset_id: ids.kr, quantity: '5', price: '13000', fee: '130', tax: '150' },
      { txn_type: 'dividend', trade_date: '2026-01-06', asset_id: ids.kr, gross_amount: '1500' },
      { txn_type: 'split', trade_date: '2026-01-07', asset_id: ids.kr, split_ratio: '2' },
      { txn_type: 'fee', trade_date: '2026-01-08', gross_amount: '1000' },
      { txn_type: 'opening_balance', trade_date: '2026-01-01', asset_id: ids.coin, quantity: '0.12345678', price: '95000000.5' },
      { txn_type: 'fx_exchange', trade_date: '2026-01-09', gross_amount: '700000', counter_currency: 'USD', counter_amount: '500' },
      { txn_type: 'buy', trade_date: '2026-01-10', asset_id: ids.us, quantity: '2', price: '150.25', fee: '1', currency: 'USD', fx_rate: '1400', fx_rate_kind: 'actual' },
      { txn_type: 'buy', trade_date: '2026-01-11', asset_id: ids.del, quantity: '5', price: '1000' },
      { txn_type: 'sell', trade_date: '2026-01-12', asset_id: ids.del, quantity: '5', price: '1100' },
    ];
    for (const [i, s] of steps.entries()) {
      const r = await T(s);
      expect(r.status, `${i} ${s.txn_type}`).toBe(201);
      ids[`t${i}`] = r.body.item.id;
    }
    const coin = (await api('GET', `/txns?asset_id=${ids.coin}`)).body.items[0];
    expect([num(coin.quantity), num(coin.price)]).toEqual(['0.12345678', '95000000.5']);
    const us = (await api('GET', `/txns?asset_id=${ids.us}`)).body.items[0];
    expect([num(us.price), num(us.fx_rate), us.fx_rate_kind, us.currency]).toEqual(['150.25', '1400', 'actual', 'USD']);
  });

  it('잘못된 입력 거부: 필수값·음수·외화 환율 없음·보유 초과 매도(서버 409)', async () => {
    const base = { account_id: ids.acc, currency: 'KRW', trade_date: '2026-01-20' };
    expect((await api('POST', '/txns', { ...base, txn_type: 'buy', asset_id: ids.kr, price: '1' })).body.field).toBe('quantity');
    expect((await api('POST', '/txns', { ...base, txn_type: 'deposit', gross_amount: '-5' })).body.field).toBe('gross_amount');
    expect((await api('POST', '/txns', { ...base, txn_type: 'buy', asset_id: ids.us, quantity: '1', price: '1', currency: 'USD' })).body.field).toBe('fx_rate');
    const over = await api('POST', '/txns', { ...base, txn_type: 'sell', asset_id: ids.kr, quantity: '31', price: '1' }); // 보유 30
    expect([over.status, over.body.field]).toEqual([409, 'insufficient_holdings']);
    const early = await api('POST', '/txns', { ...base, trade_date: '2026-01-02', txn_type: 'sell', asset_id: ids.kr, quantity: '1', price: '1' }); // 첫 매수 전
    expect([early.status, early.body.field]).toEqual([409, 'insufficient_holdings']);
    const foreign = await api('POST', '/txns', { ...base, txn_type: 'buy', asset_id: ids.kr, quantity: '1', price: '1', account_id: '00000000-0000-4000-8000-000000000000' });
    expect([foreign.status, foreign.body.field]).toEqual([400, 'reference']);
  });

  it('수정·삭제 정합성: 매도를 보유 초과로 고치면 409, 수수료 수정은 200, 매수 삭제로 이후 매도가 넘치면 409, 무관한 거래 삭제는 200', async () => {
    const sellBody = { account_id: ids.acc, currency: 'KRW', txn_type: 'sell', trade_date: '2026-01-05', asset_id: ids.kr, quantity: '21', price: '13000', fee: '130', tax: '150' };
    expect((await api('PUT', `/txns/${ids.t3}`, sellBody)).body.field).toBe('insufficient_holdings');
    const fixFee = await api('PUT', `/txns/${ids.t3}`, { ...sellBody, quantity: '5', fee: '130' });
    expect(fixFee.status).toBe(200);
    const delBuy = await api('DELETE', `/txns/${ids.t10}`); // del 자산: 매수 5 삭제 → 매도 5 가 넘침
    expect([delBuy.status, delBuy.body.field]).toEqual([409, 'insufficient_holdings']);
    const extra = await api('POST', '/txns', { account_id: ids.acc, currency: 'KRW', txn_type: 'interest', trade_date: '2026-01-13', gross_amount: '10', memo: 'E2E-TEST 삭제 대상' });
    expect((await api('DELETE', `/txns/${extra.body.item.id}`)).status).toBe(200);
    expect((await api('DELETE', `/txns/${extra.body.item.id}`)).status).toBe(404); // 이미 삭제
  });

  it('참조 보호: 거래가 있는 계좌·자산 삭제는 409 in_use', async () => {
    expect((await api('DELETE', `/accounts/${ids.acc}`)).body).toEqual({ error: 'conflict', field: 'in_use' });
    expect((await api('DELETE', `/assets/${ids.kr}`)).body).toEqual({ error: 'conflict', field: 'in_use' });
  });

  it('직접 입력 가격 저장·조회(0006), 시세 없는 자산은 가격 없음', async () => {
    const put = await api('PUT', '/prices', { asset_id: ids.kr, price_date: '2026-01-09', close: '6000', currency: 'KRW' });
    expect(put.status).toBe(200);
    const again = await api('PUT', '/prices', { asset_id: ids.kr, price_date: '2026-01-09', close: '6000', currency: 'KRW' }); // 같은 날 다시 → 갱신
    expect(again.status).toBe(200);
    const latest = (await api('GET', '/prices/latest')).body.items as any[];
    const kr = latest.filter((p) => p.asset_id === ids.kr);
    expect(kr).toHaveLength(1);
    expect([num(kr[0].close), kr[0].source_id, kr[0].price_date]).toEqual(['6000', 'manual', '2026-01-09']);
    expect(latest.some((p) => p.asset_id === ids.us)).toBe(false);
    expect((await api('GET', '/fx/latest')).status).toBe(200);
  });

  it('GET /portfolio: 이 사용자 데이터만, 시험 계좌·자산·거래 포함', async () => {
    const p = await api('GET', '/portfolio');
    expect(p.status).toBe(200);
    expect((p.body.accounts as any[]).some((a) => a.id === ids.acc)).toBe(true);
    expect((p.body.txns as any[]).filter((t) => t.account_id === ids.acc)).toHaveLength(12); // 삭제 표시한 이자 거래는 제외
  });
});
