// 투자 설정·월별 계획 API(Phase 7-2): 인증·검증·상태 전환·중복 승인 차단·user_id 무시(가짜 DB)
import { describe, expect, it } from 'vitest';
import { createHandler } from '../src/app';
import type { Rows, Statement } from '../src/db';
import { makeToken, req, testDeps } from './helpers';

const PLAN = '55555555-5555-4555-8555-555555555555';
const AST = '22222222-2222-4222-8222-222222222222';
const AST2 = '33333333-3333-4333-8333-333333333333';

type Responder = (s: Statement[], n: number) => Rows[];
async function call(path: string, init: RequestInit & { json?: unknown; noToken?: boolean } = {}, rows?: Responder) {
  const t = testDeps();
  let n = 0;
  t.db.next = async (s) => (rows ? rows(s, n++) : [[{ status: 'ok' }], ...s.slice(1).map(() => [])]);
  const headers = new Headers(init.headers);
  if (init.json !== undefined) headers.set('content-type', 'application/json');
  const res = await createHandler(t.deps)(
    req(path, { ...init, headers, body: init.json !== undefined ? JSON.stringify(init.json) : init.body, token: init.noToken ? undefined : await makeToken() }),
  );
  const text = await res.text();
  return { res, body: text ? (JSON.parse(text) as Record<string, any>) : null, db: t.db };
}
const sqlOf = (db: { calls: Statement[][] }) => db.calls.flat().map((s) => s.text);

const plan = (status: string) => ({ id: PLAN, plan_month: '2026-12-01', budget: '1000000', status, cash_reserve: '100000', params: {} });
const items = [
  { asset_id: AST, action: 'increase', recommended_amount: '900000', current_weight: '0.2', post_weight: '0.3', recommended_weight: '0.4' },
  { asset_id: AST2, action: 'maintain', recommended_amount: '0' },
];
const newPlan = { plan_month: '2026-12', budget: '1000000', cash_reserve: '100000', engine_version: 'alloc-1', params: { note: 'x' }, items };

describe('투자 설정', () => {
  it('토큰 없이 401, DB 0회(설정·계획 API 전부)', async () => {
    for (const [path, method] of [
      ['/settings', 'GET'], ['/settings/budget', 'PUT'], ['/settings/targets', 'PUT'], ['/settings/risk', 'PUT'], ['/settings/asset-targets', 'PUT'],
      ['/plans', 'GET'], ['/plans', 'POST'], [`/plans/${PLAN}`, 'PUT'], [`/plans/${PLAN}/approve`, 'POST'], [`/plans/${PLAN}/execute`, 'POST'], [`/plans/${PLAN}/cancel`, 'POST'],
    ] as const) {
      const { res, db } = await call(path, { method, noToken: true, json: method === 'GET' || path.endsWith('approve') || path.endsWith('cancel') ? undefined : {} });
      expect(res.status, `${method} ${path}`).toBe(401);
      expect(db.calls).toHaveLength(0);
    }
  });

  it('GET /settings: 그 달 기준 예산·목표·위험 조회, 미설정은 null', async () => {
    const { body, db } = await call('/settings?month=2026-12', {}, () => [[{}], [], [], [], []]);
    expect(body).toEqual({ month: '2026-12-01', budget: null, budget_history: [], targets: [], risk: null });
    expect(db.calls[0]![1]!.params).toEqual(['2026-12-01']);
  });

  it('PUT /settings/budget: 고정 방식만, 원 단위 정수, user_id 무시', async () => {
    const ok = await call('/settings/budget', { method: 'PUT', json: { effective_month: '2026-12', salary_mode: 'fixed', monthly_salary: '4000000', monthly_budget: '1000000', user_id: 'uid-B' } }, () => [[{}], [{ effective_month: '2026-12-01' }]]);
    expect(ok.res.status).toBe(200);
    expect(ok.db.calls[0]![1]!.params).toEqual(['2026-12-01', '4000000', '1000000']);
    expect(JSON.stringify(ok.db.calls)).not.toContain('uid-B');
    for (const [patch, field] of [
      [{ salary_mode: 'variable' }, 'salary_mode'],
      [{ monthly_budget: '1000.5' }, 'monthly_budget'],
      [{ monthly_salary: '-1' }, 'monthly_salary'],
      [{ effective_month: '2026-13' }, 'effective_month'],
    ] as const) {
      const r = await call('/settings/budget', { method: 'PUT', json: { monthly_budget: '1', ...patch } });
      expect([r.res.status, r.body?.field], field).toEqual([400, field]);
      expect(r.db.calls).toHaveLength(0);
    }
  });

  it('PUT /settings/targets: 합계 100% 정확히, 최대 ≥ 목표, 같은 달 행 교체', async () => {
    const good = [
      { asset_class: 'kr_stock', target_weight: '0.333333', max_weight: '0.5' },
      { asset_class: 'global_stock', target_weight: '0.333333' },
      { asset_class: 'cash_equivalent', target_weight: '0.333334' },
    ];
    const ok = await call('/settings/targets', { method: 'PUT', json: { effective_month: '2026-12', items: good } }, (s) => [[{}], [], good]);
    expect(ok.res.status).toBe(200);
    const [, del, ins] = ok.db.calls[0]!;
    expect(del!.text).toMatch(/^delete from target_allocation where effective_month = \$1::date$/);
    expect(JSON.parse(ins!.params[1] as string)).toHaveLength(3);
    for (const [items2, field] of [
      [[{ asset_class: 'kr_stock', target_weight: '0.5' }, { asset_class: 'bond', target_weight: '0.4' }], 'target_weight'], // 90%
      [[{ asset_class: 'kr_stock', target_weight: '0.6', max_weight: '0.5' }, { asset_class: 'bond', target_weight: '0.4' }], 'max_weight'],
      [[{ asset_class: 'kr_stock', target_weight: '1.2' }], 'target_weight'],
      [[{ asset_class: 'kr_stock', target_weight: '0.5' }, { asset_class: 'kr_stock', target_weight: '0.5' }], 'items'],
      [[{ asset_class: 'gold', target_weight: '1' }], 'asset_class'],
    ] as const) {
      const r = await call('/settings/targets', { method: 'PUT', json: { items: items2 } });
      expect([r.res.status, r.body?.field], JSON.stringify(items2)).toEqual([400, field]);
      expect(r.db.calls).toHaveLength(0);
    }
  });

  it('PUT /settings/risk: 최소 ≤ 최대 현금, 종목별 최대 > 0, 현금 확보 비율은 jsonb default', async () => {
    const body = { effective_month: '2026-12', min_cash_weight: '0.05', max_cash_weight: '0.3', max_single_asset_weight: '0.2', cash_reserve_ratio: '0.1' };
    const ok = await call('/settings/risk', { method: 'PUT', json: body }, () => [[{}], [{ effective_month: '2026-12-01' }]]);
    expect(ok.db.calls[0]![1]!.params).toEqual(['2026-12-01', '0.05', '0.3', '0.2', 7, '{"default":"0.1"}']);
    expect((await call('/settings/risk', { method: 'PUT', json: { ...body, min_cash_weight: '0.4' } })).body?.field).toBe('min_cash_weight');
    expect((await call('/settings/risk', { method: 'PUT', json: { ...body, max_single_asset_weight: '0' } })).body?.field).toBe('max_single_asset_weight');
    expect((await call('/settings/risk', { method: 'PUT', json: { ...body, cash_reserve_ratio: '1.5' } })).body?.field).toBe('cash_reserve_ratio');
  });

  it('PUT /settings/asset-targets: 종목 목표 비중(null = 자동), 없는 자산은 missing', async () => {
    const r = await call('/settings/asset-targets', { method: 'PUT', json: { items: [{ asset_id: AST, target_weight: '0.1' }, { asset_id: AST2, target_weight: null }] } }, () => [[{}], [{ id: AST }]]);
    expect(r.body).toEqual({ updated: [AST], missing: [AST2] });
    expect(JSON.parse(r.db.calls[0]![1]!.params[0] as string)).toEqual([{ asset_id: AST, w: '0.1' }, { asset_id: AST2, w: null }]);
    expect((await call('/settings/asset-targets', { method: 'PUT', json: { items: [{ asset_id: AST, target_weight: '2' }] } })).body?.field).toBe('target_weight');
  });

  it('자산 수정은 양식이 다루는 meta 키만 바꾸고 target_weight 는 보존', async () => {
    const r = await call(`/assets/${AST}`, { method: 'PUT', json: { name: 'a', currency: 'KRW', asset_class: 'kr_stock' } }, () => [[{}], [{ id: AST }]]);
    expect(r.db.calls[0]![1]!.text).toContain("meta = (coalesce(meta, '{}'::jsonb) - 'country' - 'memo' - 'default_account_id') || $9::jsonb");
  });
});

describe('월별 계획', () => {
  it('POST /plans: 합계 검증(Σ + 현금 유보 = 예산) 실패 → 400, DB 0회', async () => {
    const r = await call('/plans', { method: 'POST', json: { ...newPlan, cash_reserve: '50000' } });
    expect([r.res.status, r.body?.field]).toEqual([400, 'cash_reserve']);
    expect(r.db.calls).toHaveLength(0);
    const dup = await call('/plans', { method: 'POST', json: { ...newPlan, items: [items[0], items[0]] } });
    expect([dup.res.status, dup.body?.field]).toEqual([400, 'items']);
    const bad = await call('/plans', { method: 'POST', json: { ...newPlan, items: [{ ...items[0], action: 'sell_all' }] } });
    expect([bad.res.status, bad.body?.field]).toEqual([400, 'action']);
  });

  it('POST /plans: 같은 달 초안 있으면 409 plan_exists, 승인된 계획 있으면 409 plan_locked(덮어쓰지 않음)', async () => {
    for (const [status, detail] of [['draft', 'plan_exists'], ['approved', 'plan_locked'], ['done', 'plan_locked']] as const) {
      const r = await call('/plans', { method: 'POST', json: newPlan }, () => [[{}], [{ id: PLAN, status }]]);
      expect([r.res.status, r.body?.field]).toEqual([409, detail]);
      expect(r.db.calls).toHaveLength(1); // 조회만, 쓰기 없음
    }
  });

  it('POST /plans: 초안 생성(서버가 id 생성, 실행 기록 키는 버림, user_id 무시), 설정 예산과 다르면 409', async () => {
    const r = await call('/plans', { method: 'POST', json: { ...newPlan, user_id: 'uid-B', params: { note: 'x', execution: { fake: true } } } }, (s, n) =>
      n === 0 ? [[{}], []] : [[{}], [plan('draft')], items],
    );
    expect(r.res.status).toBe(201);
    const [, ins, insItems] = r.db.calls[1]!;
    expect(ins!.text).toMatch(/^insert into monthly_plan/);
    expect(ins!.params[1]).toBe('2026-12-01');
    expect(JSON.parse(ins!.params[4] as string)).toEqual({ note: 'x', edited: false });
    expect(insItems!.params[0]).toBe(ins!.params[0]); // 같은 계획 id
    expect(JSON.parse(insItems!.params[1] as string).every((i: any) => i.approved_amount === null)).toBe(true);
    expect(JSON.stringify(r.db.calls)).not.toContain('uid-B');
    expect(sqlOf(r.db).some((t) => /\btxn\b/.test(t))).toBe(false); // 거래 표는 건드리지 않음

    const mismatch = await call('/plans', { method: 'POST', json: newPlan }, (s, n) => (n === 0 ? [[{}], []] : [[{}], [], []]));
    expect([mismatch.res.status, mismatch.body?.field]).toEqual([409, 'budget']);
  });

  it('PUT /plans/:id: 초안만 수정(수정 표시), 승인된 계획은 409 already_approved·쓰기 없음', async () => {
    const edit = { cash_reserve: '200000', items: [{ ...items[0], approved_amount: '800000' }, items[1]] };
    const ok = await call(`/plans/${PLAN}`, { method: 'PUT', json: edit }, (s, n) => (n === 0 ? [[{}], [plan('draft')]] : [[{}], [plan('draft')], [], items]));
    expect(ok.res.status).toBe(200);
    expect(JSON.parse(ok.db.calls[1]![1]!.params[1] as string).edited).toBe(true);
    expect(ok.db.calls[1]![2]!.text).toContain("status = 'draft'"); // 항목 삭제도 초안 조건
    const locked = await call(`/plans/${PLAN}`, { method: 'PUT', json: edit }, () => [[{}], [plan('approved')]]);
    expect([locked.res.status, locked.body?.field]).toEqual([409, 'already_approved']);
    expect(locked.db.calls).toHaveLength(1);
    const over = await call(`/plans/${PLAN}`, { method: 'PUT', json: { ...edit, cash_reserve: '300000' } }, () => [[{}], [plan('draft')]]);
    expect([over.res.status, over.body?.field]).toEqual([400, 'cash_reserve']);
  });

  it('POST /plans/:id/approve: 초안 → 승인, 중복 승인 409, 합계 불일치 409', async () => {
    const ok = await call(`/plans/${PLAN}/approve`, { method: 'POST' }, (s, n) => (n === 0 ? [[{}], [plan('draft')]] : [[{}], [], [plan('approved')]]));
    expect([ok.res.status, ok.body?.item.status]).toEqual([200, 'approved']);
    const [, setItems, setPlan] = ok.db.calls[1]!;
    expect(setItems!.text).toContain('approved_amount = coalesce(approved_amount, recommended_amount)');
    expect(setPlan!.text).toContain("p.status = 'draft'");
    for (const [status, detail] of [['approved', 'already_approved'], ['done', 'plan_executed'], ['cancelled', 'plan_cancelled']] as const) {
      const dup = await call(`/plans/${PLAN}/approve`, { method: 'POST' }, () => [[{}], [plan(status)]]);
      expect([dup.res.status, dup.body?.field]).toEqual([409, detail]);
      expect(dup.db.calls).toHaveLength(1);
    }
    // 동시에 두 번 눌러 둘째가 0행이면(이미 승인) 409
    const race = await call(`/plans/${PLAN}/approve`, { method: 'POST' }, (s, n) => (n === 0 ? [[{}], [plan('draft')]] : n === 1 ? [[{}], [], []] : [[{}], [plan('approved')]]));
    expect([race.res.status, race.body?.field]).toEqual([409, 'already_approved']);
    const sum = await call(`/plans/${PLAN}/approve`, { method: 'POST' }, (s, n) => (n === 1 ? [[{}], [], []] : [[{}], [plan('draft')]]));
    expect([sum.res.status, sum.body?.field]).toEqual([409, 'cash_reserve']);
  });

  it('POST /plans/:id/execute: 승인된 계획만 실행 기록, 거래 표 변경 없음 / 초안 409', async () => {
    const body = { executed_on: '2026-12-05', items: [{ asset_id: AST, amount: '880000', memo: '9주 매수' }], memo: '직접 거래' };
    const ok = await call(`/plans/${PLAN}/execute`, { method: 'POST', json: body }, (s, n) => (n === 0 ? [[{}], [plan('approved')]] : [[{}], [plan('done')]]));
    expect([ok.res.status, ok.body?.item.status]).toEqual([200, 'done']);
    const exec = JSON.parse(ok.db.calls[1]![1]!.params[1] as string);
    expect([exec.executed_on, exec.items[0].amount, exec.memo]).toEqual(['2026-12-05', '880000', '직접 거래']);
    expect(sqlOf(ok.db).some((t) => /\btxn\b/.test(t))).toBe(false);
    const draft = await call(`/plans/${PLAN}/execute`, { method: 'POST', json: body }, () => [[{}], [plan('draft')]]);
    expect([draft.res.status, draft.body?.field]).toEqual([409, 'not_approved']);
    const twice = await call(`/plans/${PLAN}/execute`, { method: 'POST', json: body }, () => [[{}], [plan('done')]]);
    expect([twice.res.status, twice.body?.field]).toEqual([409, 'plan_executed']);
  });

  it('POST /plans/:id/cancel: 초안·승인만(행 보존), 실행 기록된 계획은 409, 없는 계획 404', async () => {
    const ok = await call(`/plans/${PLAN}/cancel`, { method: 'POST' }, () => [[{}], [plan('cancelled')]]);
    expect(ok.db.calls[0]![1]!.text).toMatch(/^update monthly_plan set status = 'cancelled'/);
    const done = await call(`/plans/${PLAN}/cancel`, { method: 'POST' }, (s, n) => (n === 0 ? [[{}], []] : [[{}], [plan('done')]]));
    expect([done.res.status, done.body?.field]).toEqual([409, 'plan_executed']);
    const none = await call(`/plans/${PLAN}/cancel`, { method: 'POST' }, () => [[{}], []]);
    expect(none.res.status).toBe(404);
  });

  it('GET /plans: 목록·항목 한 트랜잭션, limit 검증', async () => {
    const r = await call('/plans?limit=12', {}, () => [[{}], [plan('draft')], items]);
    expect(r.db.calls[0]![1]!.params).toEqual([12]);
    expect(r.body?.plan_items).toHaveLength(2);
    expect((await call('/plans?limit=0')).res.status).toBe(400);
    expect((await call('/plans/abc')).res.status).toBe(400);
  });
});
