// Phase 7-2 실제 개발 DB 통합 시험 — 승인된 임시 mb_api LOGIN 동안만 실행된다(workers/.dev.vars 가 있을 때).
// 실제 mb_api·실제 RLS·등록 UID 로 Workers 처리기를 실행한다(토큰 서명만 테스트 키).
// 시험 데이터는 실제 사용자 UID 로 만들어지므로 다음으로만 구분한다(정리: scripts/e2e-plan-cleanup.mjs):
//   설정 = 적용 월 2099-01 이후, 계획 = 계획 월 2099 + params.e2e 'E2E-…', 자산 = 이름 'E2E-PLAN …'(거래 없음)
// 기존 계좌·자산·거래·asset.meta 는 읽기만 한다. UID·주소는 출력하지 않는다.
import { env } from 'cloudflare:test';
import { neon } from '@neondatabase/serverless';
import { describe, expect, it } from 'vitest';
import { createHandler } from '../src/app';
import { neonDb } from '../src/db';
import { makeToken, req, testDeps } from './helpers';
import { realOn } from './real-plans';

// 명령에서 MB_REAL_TESTS=phase72-real 와 MB_REAL_CALLS 를 직접 지정했을 때만 실행(.dev.vars 의 키만으로는 실행되지 않음, test/real-plans.ts)
const ON = realOn(env.MB_REAL_TESTS, 'phase72-real');

const url = env.P6_DB_URL;
const uid = env.P6_UID;
const ownerUrl = env.NEON_TEST_URL;
const RUN = new Date().toISOString().slice(0, 19).replace(/[-:T]/g, '');
const TAG = `E2E-PLAN-${RUN}`;
const nowSec = () => Math.floor(Date.now() / 1000);
const UNREGISTERED = 'e2e-unregistered-uid';

function handler(extraAllowed: string[] = []) {
  const t = testDeps({ dbFor: (u) => neonDb(u) });
  t.deps.config = { ...t.deps.config!, allowedUids: new Set([uid, ...extraAllowed]), databaseUrl: url };
  t.deps.nowSec = nowSec;
  return createHandler(t.deps);
}
const token = (sub = uid) => {
  const n = nowSec();
  return makeToken({ claims: { sub, user_id: sub, iat: n - 10, exp: n + 3000, auth_time: n - 60 } });
};
async function api(method: string, path: string, json?: unknown, opts: { sub?: string; allow?: string[] } = {}) {
  const headers: Record<string, string> = json === undefined ? {} : { 'content-type': 'application/json' };
  const res = await handler(opts.allow)(req(path, { method, headers, body: json === undefined ? undefined : JSON.stringify(json), token: await token(opts.sub) }));
  const text = await res.text();
  return { status: res.status, body: (text ? JSON.parse(text) : null) as Record<string, any> };
}
async function owner<T = Record<string, any>>(text: string, params: unknown[] = []): Promise<T[]> {
  const sql = neon(ownerUrl);
  const [rows] = await sql.transaction([sql.query(text, params)], { readOnly: true });
  return rows as T[];
}
const TXN_SUM = "select count(*)::int n, md5(coalesce(string_agg(x::text, '|' order by id), '')) h from txn x";
const META_SUM = "select md5(coalesce(string_agg(id::text || ':' || meta::text, '|' order by id), '')) h from asset where name not like 'E2E-PLAN%'";
const S: Record<string, any> = {};

describe.skipIf(!ON || !url || !uid || !ownerUrl)('Phase 7-2 실제 개발 DB 통합(설정·계획)', () => {
  it('0. 사전 조건: 2099 시험 데이터 없음, 기준값 기록(거래·기존 asset.meta)', async () => {
    const left = await owner<{ n: number }>(
      "select (select count(*) from settings_history where effective_month >= '2099-01-01') + (select count(*) from target_allocation where effective_month >= '2099-01-01') + " +
        "(select count(*) from risk_policy where effective_month >= '2099-01-01') + (select count(*) from monthly_plan where plan_month >= '2099-01-01') + " +
        "(select count(*) from asset where name like 'E2E-PLAN%') as n",
    );
    expect(Number(left[0]!.n), '이전 시험 데이터가 남아 있음 → scripts/e2e-plan-cleanup.mjs 실행').toBe(0);
    S.txn = (await owner(TXN_SUM))[0];
    S.meta = (await owner(META_SUM))[0]!.h;
    S.today = (await api('GET', '/settings')).body; // 현재 달 기준(시험 전)
  });

  it('1. 투자 설정 저장·조회(2099-01부터), 현재 달 설정 화면은 영향 없음', async () => {
    expect((await api('GET', '/settings?month=2099-02')).body).toMatchObject({ month: '2099-02-01', budget: S.today.budget, risk: S.today.risk });
    const b = await api('PUT', '/settings/budget', { effective_month: '2099-01', salary_mode: 'fixed', monthly_salary: '4000000', monthly_budget: '1000000', user_id: 'someone-else' });
    expect(b.status).toBe(200);
    const t = await api('PUT', '/settings/targets', {
      effective_month: '2099-01',
      items: [
        { asset_class: 'kr_stock', target_weight: '0.6', max_weight: '0.8' },
        { asset_class: 'cash_equivalent', target_weight: '0.4' },
      ],
    });
    expect(t.status).toBe(200);
    const r = await api('PUT', '/settings/risk', { effective_month: '2099-01', min_cash_weight: '0.1', max_cash_weight: '0.5', max_single_asset_weight: '0.9', cash_reserve_ratio: '0.1' });
    expect(r.status).toBe(200);
    const got = (await api('GET', '/settings?month=2099-02')).body;
    expect(got.budget).toMatchObject({ effective_month: '2099-01-01', monthly_salary: '4000000', monthly_budget: '1000000' });
    expect(got.targets.map((x: any) => [x.asset_class, Number(x.target_weight), x.max_weight === null ? null : Number(x.max_weight)])).toEqual([
      ['cash_equivalent', 0.4, null],
      ['kr_stock', 0.6, 0.8],
    ]);
    expect([Number(got.risk.min_cash_weight), Number(got.risk.max_cash_weight), got.risk.cash_ratio_by_stance.default, got.risk.stale_price_days]).toEqual([0.1, 0.5, '0.1', 7]);
    // 오늘 기준 조회는 시험 전과 같다(2099 행은 보이지 않음)
    const today = (await api('GET', '/settings')).body;
    expect([today.budget, today.targets, today.risk]).toEqual([S.today.budget, S.today.targets, S.today.risk]);
    // 소유자: 저장된 행의 user_id = 등록 UID(본문의 user_id 무시)
    const own = await owner<{ ok: boolean }>("select bool_and(user_id = $1) ok from settings_history where effective_month >= '2099-01-01'", [uid]);
    expect(own[0]!.ok).toBe(true);
  });

  it('2. 목표 비중 합계 검증: 90%·중복·최대<목표 → 400, 저장값 그대로', async () => {
    for (const items of [
      [{ asset_class: 'kr_stock', target_weight: '0.5' }, { asset_class: 'cash_equivalent', target_weight: '0.4' }],
      [{ asset_class: 'kr_stock', target_weight: '0.5' }, { asset_class: 'kr_stock', target_weight: '0.5' }],
      [{ asset_class: 'kr_stock', target_weight: '0.6', max_weight: '0.5' }, { asset_class: 'cash_equivalent', target_weight: '0.4' }],
    ]) {
      expect((await api('PUT', '/settings/targets', { effective_month: '2099-01', items })).status).toBe(400);
    }
    const n = await owner<{ n: number }>("select count(*)::int n from target_allocation where effective_month = '2099-01-01'");
    expect(n[0]!.n).toBe(2);
  });

  it('3. 잘못된 위험 설정 차단: 최소>최대, 종목 최대 0, 비율>100% → 400, 저장값 그대로', async () => {
    const base = { effective_month: '2099-01', min_cash_weight: '0.1', max_cash_weight: '0.5', max_single_asset_weight: '0.9', cash_reserve_ratio: '0.1' };
    for (const [patch, field] of [
      [{ min_cash_weight: '0.6' }, 'min_cash_weight'],
      [{ max_single_asset_weight: '0' }, 'max_single_asset_weight'],
      [{ cash_reserve_ratio: '1.5' }, 'cash_reserve_ratio'],
    ] as const) {
      const r = await api('PUT', '/settings/risk', { ...base, ...patch });
      expect([r.status, r.body.field]).toEqual([400, field]);
    }
    const risk = await owner("select min_cash_weight::text a, max_single_asset_weight::text b from risk_policy where effective_month = '2099-01-01'");
    expect([Number(risk[0]!.a), Number(risk[0]!.b)]).toEqual([0.1, 0.9]);
  });

  it('4. 월별 계획 생성(2099-02): 시험 자산·종목 목표, 예산 불일치·중복 409', async () => {
    const a = await api('POST', '/assets', { name: `E2E-PLAN 국내 ${RUN}`, symbol: `E2EPLAN${RUN}`, exchange: 'KRX', currency: 'KRW', asset_class: 'kr_stock' });
    expect(a.status).toBe(201);
    S.asset = a.body.item.id;
    const at = await api('PUT', '/settings/asset-targets', { items: [{ asset_id: S.asset, target_weight: '0.6' }] });
    expect(at.body).toEqual({ updated: [S.asset], missing: [] });
    const assets = (await api('GET', '/assets')).body.items as any[];
    expect(assets.find((x) => x.id === S.asset).meta.target_weight).toBe('0.6');
    const plan = {
      plan_month: '2099-02', budget: '1000000', cash_reserve: '100000', engine_version: 'alloc-1',
      params: { e2e: TAG }, items: [{ asset_id: S.asset, action: 'new_entry', recommended_amount: '900000', recommended_weight: '0.6' }],
      user_id: 'someone-else',
    };
    const c = await api('POST', '/plans', plan);
    expect(c.status).toBe(201);
    expect(c.body.item).toMatchObject({ plan_month: '2099-02-01', status: 'draft', budget: '1000000', cash_reserve: '100000' });
    expect(c.body.item.params).toEqual({ e2e: TAG, edited: false });
    expect(c.body.plan_items.map((i: any) => [i.asset_id, i.action, i.recommended_amount, i.approved_amount])).toEqual([[S.asset, 'new_entry', '900000', null]]);
    S.plan = c.body.item.id;
    const own = await owner<{ ok: boolean }>('select bool_and(user_id = $1) ok from (select user_id from monthly_plan where id = $2 union all select user_id from plan_item where plan_id = $2) x', [uid, S.plan]);
    expect(own[0]!.ok).toBe(true);
    expect((await api('POST', '/plans', plan)).body.field).toBe('plan_exists');
    const mismatch = await api('POST', '/plans', { ...plan, plan_month: '2099-03', budget: '999', cash_reserve: '99', items: [{ ...plan.items[0], recommended_amount: '900' }] });
    expect([mismatch.status, mismatch.body.field]).toEqual([409, 'budget']);
  });

  it('5. 계획 수정: 승인 금액·현금 유보 변경 → 수정 표시, 합계 불일치 400', async () => {
    const edit = { cash_reserve: '200000', params: { e2e: TAG }, items: [{ asset_id: S.asset, action: 'new_entry', recommended_amount: '900000', approved_amount: '800000', recommended_weight: '0.6' }] };
    const r = await api('PUT', `/plans/${S.plan}`, edit);
    expect(r.status).toBe(200);
    expect(r.body.item.params.edited).toBe(true);
    expect(r.body.item.cash_reserve).toBe('200000');
    expect(r.body.plan_items[0].approved_amount).toBe('800000');
    expect((await api('PUT', `/plans/${S.plan}`, { ...edit, cash_reserve: '300000' })).body.field).toBe('cash_reserve');
    // 다른 사용자 자산(존재하지 않는 id) 참조 → 소유자 외래키로 거부
    const bad = await api('PUT', `/plans/${S.plan}`, { ...edit, items: [{ ...edit.items[0], asset_id: '00000000-0000-4000-8000-000000000000' }] });
    expect(bad.status).toBe(400);
    expect((await api('GET', `/plans/${S.plan}`)).body.plan_items[0].asset_id).toBe(S.asset); // 실패한 수정은 반영 안 됨
  });

  it('6. 승인 → 승인 금액 확정, 승인 시각 기록', async () => {
    const r = await api('POST', `/plans/${S.plan}/approve`);
    expect([r.status, r.body.item.status]).toEqual([200, 'approved']);
    expect(r.body.item.approved_at).toBeTruthy();
    const got = await api('GET', `/plans/${S.plan}`);
    expect(got.body.plan_items[0].approved_amount).toBe('800000');
  });

  it('7. 중복 승인 차단·승인 계획 수정·덮어쓰기 차단, DB 트리거도 항목 수정을 막음', async () => {
    expect((await api('POST', `/plans/${S.plan}/approve`)).body.field).toBe('already_approved');
    expect((await api('PUT', `/plans/${S.plan}`, { cash_reserve: '100000', items: [] })).body.field).toBe('already_approved');
    expect((await api('POST', '/plans', { plan_month: '2099-02', budget: '1000000', cash_reserve: '1000000', engine_version: 'alloc-1', params: { e2e: TAG }, items: [] })).body.field).toBe('plan_locked');
    // mb_api 로 직접 항목을 고치려 해도 승인된 계획은 트리거가 거부(23514)
    const sql = neon(url);
    const e = await sql
      .transaction([sql.query('select mb_begin_request($1, $2, true)', [uid, nowSec()]), sql.query('update plan_item set approved_amount = 1 where plan_id = $1', [S.plan])])
      .catch((x: unknown) => x);
    expect((e as { code?: string }).code).toBe('23514');
    expect((await api('GET', `/plans/${S.plan}`)).body.plan_items[0].approved_amount).toBe('800000');
  });

  it('8. 실행 기록 등록 → done, 재기록·취소 409', async () => {
    const body = { executed_on: '2099-02-05', items: [{ asset_id: S.asset, amount: '780000', memo: 'E2E 실행' }], memo: TAG };
    const r = await api('POST', `/plans/${S.plan}/execute`, body);
    expect([r.status, r.body.item.status]).toEqual([200, 'done']);
    expect(r.body.item.params.execution).toMatchObject({ executed_on: '2099-02-05', memo: TAG, items: [{ asset_id: S.asset, amount: '780000', memo: 'E2E 실행' }] });
    expect((await api('POST', `/plans/${S.plan}/execute`, body)).body.field).toBe('plan_executed');
    expect((await api('POST', `/plans/${S.plan}/cancel`)).body.field).toBe('plan_executed');
  });

  it('9. 계획 취소·이력 보존: 2099-03 초안 → 취소 → 같은 달 재생성 가능, 목록에 모두 남음', async () => {
    const plan = { plan_month: '2099-03', budget: '1000000', cash_reserve: '1000000', engine_version: 'alloc-1', params: { e2e: TAG }, items: [{ asset_id: S.asset, action: 'maintain', recommended_amount: '0' }] };
    const c1 = await api('POST', '/plans', plan);
    expect(c1.status).toBe(201);
    const x1 = await api('POST', `/plans/${c1.body.item.id}/cancel`);
    expect(x1.body.item.status).toBe('cancelled');
    expect((await api('POST', `/plans/${c1.body.item.id}/approve`)).body.field).toBe('plan_cancelled');
    const c2 = await api('POST', '/plans', plan);
    expect(c2.status).toBe(201);
    await api('POST', `/plans/${c2.body.item.id}/cancel`);
    const list = (await api('GET', '/plans?limit=120')).body;
    const mine = (list.items as any[]).filter((p) => p.params?.e2e === TAG);
    expect(mine.map((p) => [p.plan_month, p.status]).sort()).toEqual([
      ['2099-02-01', 'done'],
      ['2099-03-01', 'cancelled'],
      ['2099-03-01', 'cancelled'],
    ]);
    expect((list.plan_items as any[]).filter((i) => mine.some((p) => p.id === i.plan_id))).toHaveLength(3);
  });

  it('10. 거래 데이터 변경 없음(전체 체크섬), 계획 항목을 가리키는 거래 0, 기존 asset.meta 그대로', async () => {
    expect((await owner(TXN_SUM))[0]).toEqual(S.txn);
    expect((await owner<{ n: number }>('select count(*)::int n from txn where plan_item_id is not null'))[0]!.n).toBe(0);
    expect((await owner(META_SUM))[0]!.h).toBe(S.meta);
  });

  it('11. 다른 사용자 UID 차단: 허용 목록 밖 403, 허용됐지만 DB 미등록 403, 남의 계획 id 404 수준', async () => {
    expect((await api('GET', '/plans', undefined, { sub: 'someone-else-uid' })).status).toBe(403);
    const unreg = await api('GET', '/plans', undefined, { sub: UNREGISTERED, allow: [UNREGISTERED] });
    expect([unreg.status, unreg.body.error]).toEqual([403, 'account_unavailable']);
    const put = await api('PUT', '/settings/budget', { monthly_budget: '1' }, { sub: UNREGISTERED, allow: [UNREGISTERED] });
    expect(put.status).toBe(403);
    expect((await api('GET', '/plans/00000000-0000-4000-8000-000000000000')).status).toBe(404);
  });

  it('12. RLS·소유권(mb_api 직접): 컨텍스트 없음·미등록 UID 는 0행·쓰기 거부, 등록 UID 는 전부', async () => {
    const sql = neon(url);
    const tables = ['settings_history', 'target_allocation', 'risk_policy', 'monthly_plan', 'plan_item'];
    const count = tables.map((t) => `(select count(*) from ${t})`).join(' + ');
    const [none] = await sql.transaction([sql.query(`select ${count} as n`)], { readOnly: true });
    const [, other] = await sql.transaction([sql.query('select mb_begin_request($1, $2, false)', [UNREGISTERED, nowSec()]), sql.query(`select ${count} as n`)], { readOnly: true });
    const [, me] = await sql.transaction([sql.query('select mb_begin_request($1, $2, true)', [uid, nowSec()]), sql.query(`select ${count} as n`)], { readOnly: true });
    const total = await owner<{ n: number }>(`select ${count} as n`);
    expect(Number((none as any[])[0].n)).toBe(0);
    expect(Number((other as any[])[0].n)).toBe(0);
    expect(Number((me as any[])[0].n)).toBe(Number(total[0]!.n));
    // 미등록 UID 컨텍스트로 쓰기 → user_id 가 채워지지 않아 거부(행 생기지 않음)
    const w = await sql
      .transaction([
        sql.query('select mb_begin_request($1, $2, false)', [UNREGISTERED, nowSec()]),
        sql.query("insert into settings_history (effective_month, monthly_budget) values ('2099-12-01', 1)"),
      ])
      .catch((x: unknown) => x);
    expect(['23502', '42501']).toContain((w as { code?: string }).code);
    // 다른 사용자 행을 바꾸려 하면 0행(현재 등록 사용자 1명이라 다른 UID 컨텍스트로 시도)
    const [, upd] = await sql.transaction([
      sql.query('select mb_begin_request($1, $2, false)', [UNREGISTERED, nowSec()]),
      sql.query("update monthly_plan set status = 'cancelled' where params->>'e2e' = $1 returning id", [TAG]),
    ]);
    expect(upd).toHaveLength(0);
    const own = await owner<{ ok: boolean }>(
      "select bool_and(user_id = $1) ok from (select user_id from monthly_plan where plan_month >= '2099-01-01' union all select user_id from plan_item where plan_id in (select id from monthly_plan where plan_month >= '2099-01-01') union all select user_id from target_allocation where effective_month >= '2099-01-01' union all select user_id from risk_policy where effective_month >= '2099-01-01') x",
      [uid],
    );
    expect(own[0]!.ok).toBe(true);
  });
});
