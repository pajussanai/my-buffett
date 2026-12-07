// 투자 설정·월별 투자 계획 API(Phase 7-2). 기존 표만 쓴다(새 표·마이그레이션 없음).
//   settings_history  : 월급·월 투자 예산(고정, 적용 시작 월)
//   target_allocation : 자산군 목표·최대 비중(ETF 묶음은 kr_etf 행에 저장)
//   risk_policy       : 최소·최대 현금, 종목별 최대, 현금 확보 비율(cash_ratio_by_stance.default), 가격 유효 일수
//   asset.meta.target_weight : 종목 목표 비중(직접 입력)
//   monthly_plan / plan_item : 계획(draft → approved → done, 또는 cancelled). 실행 기록은 params.execution 에만 남기고
//                              거래(txn)는 만들거나 바꾸지 않는다.
// 모든 SQL 은 runAsUser 로 [mb_begin_request, ...] 한 트랜잭션에서 실행되고 RLS 가 다른 사용자 행을 막는다.
// user_id 는 SQL 에 넣지 않는다(DB 기본값·트리거가 토큰의 사용자로 채움). 상태 전환은 WHERE status 조건으로 원자적으로 한다.
import { runAsUser, type Rows, type Statement } from './db';
import { ApiError } from './errors';
import { ASSET_CLASSES, created, type Ctx } from './resources';
import { type Body, date, decimal, int, invalid, isUuid, oneOf, text, uuid } from './validate';

export const PLAN_ACTIONS = ['increase', 'maintain', 'reduce', 'hold_off', 'new_entry'] as const;
const ENGINE_VERSION_MAX = 40;
const MAX_ITEMS = 200;

const PLAN_COLS =
  'id::text as id, plan_month::text as plan_month, budget::text as budget, status, method, engine_version, params, ' +
  'cash_reserve::text as cash_reserve, created_at::text as created_at, approved_at::text as approved_at';
const ITEM_COLS =
  'id::text as id, plan_id::text as plan_id, asset_id::text as asset_id, action, recommended_amount::text as recommended_amount, ' +
  'approved_amount::text as approved_amount, current_weight::text as current_weight, post_weight::text as post_weight, ' +
  'recommended_weight::text as recommended_weight, note';
const DRAFT = "exists (select 1 from monthly_plan where id = $1::uuid and status = 'draft')";
const ITEM_RECORD =
  'x(asset_id uuid, action text, recommended_amount numeric, approved_amount numeric, current_weight numeric, ' +
  'post_weight numeric, recommended_weight numeric, note text)';

export const PLAN_SQL = {
  budgetFor:
    'select effective_month::text as effective_month, monthly_salary::text as monthly_salary, monthly_budget::text as monthly_budget, currency ' +
    'from settings_history where effective_month <= $1::date order by effective_month desc limit 1',
  budgetHistory:
    'select effective_month::text as effective_month, monthly_salary::text as monthly_salary, monthly_budget::text as monthly_budget ' +
    'from settings_history order by effective_month desc limit 24',
  targetsFor:
    'select effective_month::text as effective_month, asset_class, target_weight::text as target_weight, max_weight::text as max_weight ' +
    'from target_allocation where effective_month = (select max(effective_month) from target_allocation where effective_month <= $1::date) ' +
    'order by asset_class',
  riskFor:
    'select effective_month::text as effective_month, min_cash_weight::text as min_cash_weight, max_cash_weight::text as max_cash_weight, ' +
    'max_single_asset_weight::text as max_single_asset_weight, max_crypto_weight::text as max_crypto_weight, stale_price_days, ' +
    'cash_ratio_by_stance from risk_policy where effective_month <= $1::date order by effective_month desc limit 1',
  upsertBudget:
    'insert into settings_history (effective_month, monthly_salary, monthly_budget) values ($1::date, $2::numeric, $3::numeric) ' +
    'on conflict (user_id, effective_month) do update set monthly_salary = excluded.monthly_salary, monthly_budget = excluded.monthly_budget ' +
    'returning effective_month::text as effective_month, monthly_salary::text as monthly_salary, monthly_budget::text as monthly_budget',
  deleteTargets: 'delete from target_allocation where effective_month = $1::date',
  insertTargets:
    'insert into target_allocation (effective_month, asset_class, target_weight, max_weight) ' +
    'select $1::date, x.asset_class, x.target_weight, x.max_weight ' +
    'from jsonb_to_recordset($2::jsonb) as x(asset_class text, target_weight numeric, max_weight numeric) ' +
    'returning asset_class, target_weight::text as target_weight, max_weight::text as max_weight',
  upsertRisk:
    'insert into risk_policy (effective_month, min_cash_weight, max_cash_weight, max_single_asset_weight, stale_price_days, cash_ratio_by_stance) ' +
    'values ($1::date, $2::numeric, $3::numeric, $4::numeric, $5::smallint, $6::jsonb) ' +
    'on conflict (user_id, effective_month) do update set min_cash_weight = excluded.min_cash_weight, ' +
    'max_cash_weight = excluded.max_cash_weight, max_single_asset_weight = excluded.max_single_asset_weight, ' +
    'stale_price_days = excluded.stale_price_days, cash_ratio_by_stance = excluded.cash_ratio_by_stance ' +
    'returning effective_month::text as effective_month',
  // 종목 목표 비중: 문자열로 저장(정밀도 유지). null 이면 키를 지워 자동(현재 평가액 비율)으로
  setAssetTargets:
    'update asset a set meta = case when x.w is null then coalesce(a.meta, \'{}\'::jsonb) - \'target_weight\' ' +
    "else coalesce(a.meta, '{}'::jsonb) || jsonb_build_object('target_weight', x.w) end " +
    'from jsonb_to_recordset($1::jsonb) as x(asset_id uuid, w text) where a.id = x.asset_id returning a.id::text as id',

  listPlans: `select ${PLAN_COLS} from monthly_plan order by plan_month desc, created_at desc limit $1`,
  listPlanItems:
    `select ${ITEM_COLS} from plan_item where plan_id in ` +
    '(select id from monthly_plan order by plan_month desc, created_at desc limit $1) order by plan_id, asset_id',
  getPlan: `select ${PLAN_COLS} from monthly_plan where id = $1::uuid`,
  getPlanItems: `select ${ITEM_COLS} from plan_item where plan_id = $1::uuid order by asset_id`,
  activePlan: "select id::text as id, status from monthly_plan where plan_month = $1::date and status <> 'cancelled'",
  // 예산은 그 달 설정값과 같아야 만든다(설정이 바뀐 사이 만든 계획 방지). 아니면 0행
  insertPlan:
    "insert into monthly_plan (id, plan_month, budget, status, method, engine_version, params, cash_reserve) " +
    "select $1::uuid, $2::date, $3::numeric, 'draft', 'rules', $4, $5::jsonb, $6::numeric " +
    'where $3::numeric = (select monthly_budget from settings_history where effective_month <= $2::date ' +
    'order by effective_month desc limit 1) ' +
    `returning ${PLAN_COLS}`,
  insertItems:
    'insert into plan_item (plan_id, asset_id, action, recommended_amount, approved_amount, current_weight, post_weight, recommended_weight, note) ' +
    'select $1::uuid, x.asset_id, x.action, x.recommended_amount, x.approved_amount, x.current_weight, x.post_weight, x.recommended_weight, x.note ' +
    `from jsonb_to_recordset($2::jsonb) as ${ITEM_RECORD} where ${DRAFT} returning ${ITEM_COLS}`,
  // 초안만 수정. 승인·실행·취소된 계획은 0행(덮어쓰지 않음)
  updateDraft:
    "update monthly_plan set params = $2::jsonb, cash_reserve = $3::numeric where id = $1::uuid and status = 'draft' " +
    `returning ${PLAN_COLS}`,
  deleteDraftItems: `delete from plan_item where plan_id = $1::uuid and ${DRAFT}`,
  // 승인: 초안이고 Σ(승인 금액 또는 추천 금액) + 현금 유보 = 예산일 때만. 두 문장이 같은 조건을 쓴다
  approveItems:
    'update plan_item set approved_amount = coalesce(approved_amount, recommended_amount) where plan_id = $1::uuid and exists ' +
    "(select 1 from monthly_plan p where p.id = $1::uuid and p.status = 'draft' and p.cash_reserve + " +
    '(select coalesce(sum(coalesce(i.approved_amount, i.recommended_amount)), 0) from plan_item i where i.plan_id = $1::uuid) = p.budget)',
  approvePlan:
    "update monthly_plan p set status = 'approved', approved_at = now() where p.id = $1::uuid and p.status = 'draft' and p.cash_reserve + " +
    '(select coalesce(sum(coalesce(i.approved_amount, i.recommended_amount)), 0) from plan_item i where i.plan_id = $1::uuid) = p.budget ' +
    `returning ${PLAN_COLS}`,
  // 실행 기록: 승인된 계획만. 거래 표는 건드리지 않는다
  recordExecution:
    "update monthly_plan set status = 'done', params = params || jsonb_build_object('execution', $2::jsonb) " +
    `where id = $1::uuid and status = 'approved' returning ${PLAN_COLS}`,
  cancelPlan:
    "update monthly_plan set status = 'cancelled' where id = $1::uuid and status in ('draft', 'approved') " +
    `returning ${PLAN_COLS}`,
} as const;

const q = (text: string, params: unknown[] = []): Statement => ({ text, params });
const rows = (r: Rows | undefined) => r ?? [];

// ───────────── 검증 ─────────────
const SCALE = 1_000_000n;
/** 0~1 비율(소수 6자리까지, DB numeric(7,6)) → 문자열 */
function ratio(b: Body, key: string, opts: { required?: boolean } = {}): string | null {
  const v = decimal(b, key, { required: opts.required, maxInt: 1, maxFrac: 6 });
  if (v !== null && toMicro(v) > SCALE) throw invalid(key);
  return v;
}
function toMicro(s: string): bigint {
  const [i, f = ''] = s.split('.');
  return BigInt(i!) * SCALE + BigInt((f + '000000').slice(0, 6));
}
/** 원 단위 금액(정수, 0 이상, 15자리까지) */
function won(b: Body, key: string, opts: { required?: boolean } = {}): string | null {
  const v = b[key];
  if (v === undefined || v === null || v === '') {
    if (opts.required) throw invalid(key);
    return null;
  }
  const s = typeof v === 'number' && Number.isSafeInteger(v) ? String(v) : typeof v === 'string' ? v.trim() : '';
  if (!/^\d{1,15}$/.test(s)) throw invalid(key);
  return s.replace(/^0+(?=\d)/, '');
}
/** YYYY-MM 또는 YYYY-MM-01 → YYYY-MM-01 */
function month(b: Body, key: string, opts: { required?: boolean } = {}): string | null {
  const v = b[key];
  if (v === undefined || v === null || v === '') {
    if (opts.required) throw invalid(key);
    return null;
  }
  const s = typeof v === 'string' ? v.trim() : '';
  const m = /^(\d{4})-(\d{2})(?:-01)?$/.exec(s);
  if (!m) throw invalid(key);
  const d = date({ [key]: `${m[1]}-${m[2]}-01` }, key, { required: true })!;
  return d;
}
function thisMonth(): string {
  return `${new Date().toISOString().slice(0, 7)}-01`;
}
function pathId(c: Ctx): string {
  const v = c.params.id;
  if (!isUuid(v)) throw invalid('id');
  return v.toLowerCase();
}
function list(b: Body, key: string, max: number): Body[] {
  const v = b[key];
  if (!Array.isArray(v) || v.length > max) throw invalid(key);
  if (!v.every((x) => x !== null && typeof x === 'object' && !Array.isArray(x))) throw invalid(key);
  return v as Body[];
}

// ───────────── 투자 설정 ─────────────
/** GET /settings?month=YYYY-MM — 그 달에 적용되는 월급·예산, 자산군 목표, 위험 설정(없으면 null = 미설정) */
export async function getSettings(c: Ctx) {
  const m = month(Object.fromEntries(c.query), 'month') ?? thisMonth();
  const [budget, history, targets, risk] = await runAsUser(c.db, c.id, [
    q(PLAN_SQL.budgetFor, [m]),
    q(PLAN_SQL.budgetHistory),
    q(PLAN_SQL.targetsFor, [m]),
    q(PLAN_SQL.riskFor, [m]),
  ]);
  return { month: m, budget: rows(budget)[0] ?? null, budget_history: rows(history), targets: rows(targets), risk: rows(risk)[0] ?? null };
}

/** PUT /settings/budget — 월급(고정)·월 투자 예산(고정). 적용 시작 월 단위로 쌓고 같은 달은 갱신 */
export async function putBudget(c: Ctx) {
  const b = c.body;
  const m = month(b, 'effective_month') ?? thisMonth();
  const mode = oneOf(b, 'salary_mode', ['fixed'] as const, { fallback: 'fixed' });
  if (mode !== 'fixed') throw invalid('salary_mode');
  const params = [m, won(b, 'monthly_salary'), won(b, 'monthly_budget')];
  return { item: rows((await runAsUser(c.db, c.id, [q(PLAN_SQL.upsertBudget, params)], 'write'))[0])[0] };
}

/** PUT /settings/targets — 자산군 목표·최대 비중(합계 정확히 100%). 그 달 행을 통째로 바꾼다 */
export async function putTargets(c: Ctx) {
  const b = c.body;
  const m = month(b, 'effective_month') ?? thisMonth();
  const items = list(b, 'items', ASSET_CLASSES.length);
  const seen = new Set<string>();
  let sum = 0n;
  const clean = items.map((it) => {
    const cls = oneOf(it, 'asset_class', ASSET_CLASSES, { required: true })!;
    if (seen.has(cls)) throw invalid('items');
    seen.add(cls);
    const w = ratio(it, 'target_weight', { required: true })!;
    const mx = ratio(it, 'max_weight');
    if (mx !== null && toMicro(mx) < toMicro(w)) throw invalid('max_weight');
    sum += toMicro(w);
    return { asset_class: cls, target_weight: w, max_weight: mx };
  });
  if (clean.length === 0 || sum !== SCALE) throw invalid('target_weight'); // 합계 100%
  const [, inserted] = await runAsUser(
    c.db,
    c.id,
    [q(PLAN_SQL.deleteTargets, [m]), q(PLAN_SQL.insertTargets, [m, JSON.stringify(clean)])],
    'write',
  );
  return { effective_month: m, items: rows(inserted) };
}

/** PUT /settings/risk — 최소·최대 현금, 종목별 최대, 현금 확보 비율, 가격 유효 일수 */
export async function putRisk(c: Ctx) {
  const b = c.body;
  const m = month(b, 'effective_month') ?? thisMonth();
  const minCash = ratio(b, 'min_cash_weight', { required: true })!;
  const maxCash = ratio(b, 'max_cash_weight', { required: true })!;
  const single = ratio(b, 'max_single_asset_weight', { required: true })!;
  const reserve = ratio(b, 'cash_reserve_ratio', { required: true })!;
  if (toMicro(minCash) > toMicro(maxCash)) throw invalid('min_cash_weight');
  if (toMicro(single) === 0n) throw invalid('max_single_asset_weight');
  const stale = int(b, 'stale_price_days', { min: 1, max: 60, fallback: 7 });
  const params = [m, minCash, maxCash, single, stale, JSON.stringify({ default: reserve })];
  await runAsUser(c.db, c.id, [q(PLAN_SQL.upsertRisk, params)], 'write');
  return { effective_month: m };
}

/** PUT /settings/asset-targets — 종목 목표 비중(asset.meta.target_weight). null 이면 자동 */
export async function putAssetTargets(c: Ctx) {
  const items = list(c.body, 'items', MAX_ITEMS);
  const seen = new Set<string>();
  const clean = items.map((it) => {
    const id = uuid(it, 'asset_id', { required: true })!.toLowerCase();
    if (seen.has(id)) throw invalid('items');
    seen.add(id);
    return { asset_id: id, w: ratio(it, 'target_weight') };
  });
  if (clean.length === 0) throw invalid('items');
  const [updated] = await runAsUser(c.db, c.id, [q(PLAN_SQL.setAssetTargets, [JSON.stringify(clean)])], 'write');
  const ok = new Set(rows(updated).map((r) => String(r.id)));
  return { updated: [...ok], missing: clean.map((x) => x.asset_id).filter((id) => !ok.has(id)) };
}

// ───────────── 월별 계획 ─────────────
function itemsBody(b: Body) {
  const items = list(b, 'items', MAX_ITEMS);
  const seen = new Set<string>();
  return items.map((it) => {
    const id = uuid(it, 'asset_id', { required: true })!.toLowerCase();
    if (seen.has(id)) throw invalid('items');
    seen.add(id);
    const w = (k: string) => decimal(it, k, { maxInt: 1, maxFrac: 6 });
    return {
      asset_id: id,
      action: oneOf(it, 'action', PLAN_ACTIONS, { required: true })!,
      recommended_amount: won(it, 'recommended_amount', { required: true })!,
      approved_amount: won(it, 'approved_amount'),
      current_weight: w('current_weight'),
      post_weight: w('post_weight'),
      recommended_weight: w('recommended_weight'),
      note: text(it, 'note', { max: 200 }),
    };
  });
}
function params(b: Body): Body {
  const p = b.params === undefined || b.params === null ? {} : b.params;
  if (typeof p !== 'object' || Array.isArray(p)) throw invalid('params');
  const { execution: _drop, ...rest } = p as Body; // 실행 기록은 실행 기록 API 로만
  return rest;
}
/** Σ(승인 금액 또는 추천 금액) + 현금 유보 = 예산 */
function assertSums(budget: string, reserve: string, items: ReturnType<typeof itemsBody>) {
  const sum = items.reduce((s, it) => s + BigInt(it.approved_amount ?? it.recommended_amount), 0n);
  const rec = items.reduce((s, it) => s + BigInt(it.recommended_amount), 0n);
  if (rec > BigInt(budget) || sum + BigInt(reserve) !== BigInt(budget)) throw invalid('cash_reserve');
}
async function current(c: Ctx, id: string) {
  const [plan] = await runAsUser(c.db, c.id, [q(PLAN_SQL.getPlan, [id])]);
  const p = rows(plan)[0];
  if (!p) throw new ApiError('not_found');
  return p;
}
function stateError(status: unknown): ApiError {
  const detail =
    status === 'approved' ? 'already_approved' : status === 'done' ? 'plan_executed' : status === 'cancelled' ? 'plan_cancelled' : 'invalid_state';
  return new ApiError('conflict', detail, detail);
}

/** GET /plans?limit — 계획 목록(과거 포함)과 항목 */
export async function listPlans(c: Ctx) {
  const b = Object.fromEntries(c.query);
  const raw = b.limit;
  if (raw !== undefined && !/^\d{1,3}$/.test(raw)) throw invalid('limit');
  const limit = int({ limit: raw === undefined ? undefined : Number(raw) }, 'limit', { min: 1, max: 120, fallback: 24 });
  const [plans, items] = await runAsUser(c.db, c.id, [q(PLAN_SQL.listPlans, [limit]), q(PLAN_SQL.listPlanItems, [limit])]);
  return { items: rows(plans), plan_items: rows(items) };
}

/** GET /plans/:id */
export async function getPlan(c: Ctx) {
  const id = pathId(c);
  const [plan, items] = await runAsUser(c.db, c.id, [q(PLAN_SQL.getPlan, [id]), q(PLAN_SQL.getPlanItems, [id])]);
  const p = rows(plan)[0];
  if (!p) throw new ApiError('not_found');
  return { item: p, plan_items: rows(items) };
}

/** POST /plans — 초안 생성. 그 달에 살아 있는 계획이 있으면 409(초안은 수정, 승인된 것은 취소 후 새로) */
export async function createPlan(c: Ctx) {
  const b = c.body;
  const m = month(b, 'plan_month', { required: true })!;
  const budget = won(b, 'budget', { required: true })!;
  const reserve = won(b, 'cash_reserve', { required: true })!;
  const engine = text(b, 'engine_version', { required: true, max: ENGINE_VERSION_MAX })!;
  const items = itemsBody(b).map((it) => ({ ...it, approved_amount: null }));
  assertSums(budget, reserve, items);
  const [active] = await runAsUser(c.db, c.id, [q(PLAN_SQL.activePlan, [m])]);
  const existing = rows(active)[0];
  if (existing) {
    const detail = existing.status === 'draft' ? 'plan_exists' : 'plan_locked';
    throw new ApiError('conflict', detail, detail);
  }
  const id = crypto.randomUUID();
  const [plan, inserted] = await runAsUser(
    c.db,
    c.id,
    [
      q(PLAN_SQL.insertPlan, [id, m, budget, engine, JSON.stringify({ ...params(b), edited: false }), reserve]),
      q(PLAN_SQL.insertItems, [id, JSON.stringify(items)]),
    ],
    'write',
  );
  const p = rows(plan)[0];
  if (!p) throw new ApiError('conflict', 'budget_mismatch', 'budget'); // 그 달 설정 예산과 다름
  return created({ item: p, plan_items: rows(inserted) });
}

/** PUT /plans/:id — 초안 수정(항목 전체 교체). regenerate=true 면 다시 계산한 초안(수정 표시 없음) */
export async function updatePlan(c: Ctx) {
  const id = pathId(c);
  const b = c.body;
  const reserve = won(b, 'cash_reserve', { required: true })!;
  const items = itemsBody(b);
  const regenerate = b.regenerate === true;
  const before = await current(c, id);
  if (before.status !== 'draft') throw stateError(before.status);
  assertSums(String(before.budget), reserve, items);
  const [plan, , inserted] = await runAsUser(
    c.db,
    c.id,
    [
      q(PLAN_SQL.updateDraft, [id, JSON.stringify({ ...params(b), edited: !regenerate }), reserve]),
      q(PLAN_SQL.deleteDraftItems, [id]),
      q(PLAN_SQL.insertItems, [id, JSON.stringify(items)]),
    ],
    'write',
  );
  const p = rows(plan)[0];
  if (!p) throw stateError((await current(c, id)).status); // 사이에 승인·취소됨
  return { item: p, plan_items: rows(inserted) };
}

/** POST /plans/:id/approve — 초안 → 승인. 이미 승인·실행·취소면 409, 합계가 예산과 다르면 409 */
export async function approvePlan(c: Ctx) {
  const id = pathId(c);
  const before = await current(c, id);
  if (before.status !== 'draft') throw stateError(before.status);
  const [, plan] = await runAsUser(c.db, c.id, [q(PLAN_SQL.approveItems, [id]), q(PLAN_SQL.approvePlan, [id])], 'write');
  const p = rows(plan)[0];
  if (!p) {
    const now = await current(c, id);
    if (now.status !== 'draft') throw stateError(now.status);
    throw new ApiError('conflict', 'budget_mismatch', 'cash_reserve');
  }
  return { item: p };
}

/** POST /plans/:id/execute — 승인된 계획에 실제 실행 내용 기록(거래 표는 바꾸지 않음) */
export async function recordExecution(c: Ctx) {
  const id = pathId(c);
  const b = c.body;
  const executedOn = date(b, 'executed_on', { required: true })!;
  const seen = new Set<string>();
  const items = list(b, 'items', MAX_ITEMS).map((it) => {
    const asset = uuid(it, 'asset_id', { required: true })!.toLowerCase();
    if (seen.has(asset)) throw invalid('items');
    seen.add(asset);
    return { asset_id: asset, amount: won(it, 'amount', { required: true })!, memo: text(it, 'memo', { max: 200 }) };
  });
  const execution = { executed_on: executedOn, recorded_at: new Date().toISOString(), items, memo: text(b, 'memo', { max: 500 }) };
  const before = await current(c, id);
  if (before.status !== 'approved') throw before.status === 'draft' ? new ApiError('conflict', 'not_approved', 'not_approved') : stateError(before.status);
  const [plan] = await runAsUser(c.db, c.id, [q(PLAN_SQL.recordExecution, [id, JSON.stringify(execution)])], 'write');
  const p = rows(plan)[0];
  if (!p) throw stateError((await current(c, id)).status);
  return { item: p };
}

/** POST /plans/:id/cancel — 초안·승인 계획 취소(행은 보존). 실행 기록된 계획은 취소할 수 없다 */
export async function cancelPlan(c: Ctx) {
  const id = pathId(c);
  const [plan] = await runAsUser(c.db, c.id, [q(PLAN_SQL.cancelPlan, [id])], 'write');
  const p = rows(plan)[0];
  if (!p) throw stateError((await current(c, id)).status);
  return { item: p };
}
