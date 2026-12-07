// 계좌·자산·거래·시세·환율 API. 모든 SQL 은 runAsUser 로 [mb_begin_request, ...] 한 트랜잭션에서 실행되고
// RLS(user_id = mb_current_user())가 다른 사용자 행을 막는다. user_id 는 SQL 에 넣지 않는다(DB 기본값이 채움).
// 요청 본문은 아래 검증 함수가 읽는 키만 쓰고 나머지(user_id 포함)는 무시한다.
import { type Db, type Rows, runAsUser, type Statement } from './db';
import { ApiError } from './errors';
import type { Identity } from './firebase';
import { assertHoldings, existingTxn, isPositionType, type PendingTxn } from './holdings';
import { type Body, bool, currency, date, decimal, int, invalid, isUuid, oneOf, text, uuid } from './validate';

export interface Ctx {
  id: Identity;
  db: Db;
  params: Record<string, string>;
  body: Body;
  query: URLSearchParams;
}

/** 새로 만든 리소스 응답(201). 그 밖의 반환값은 200 */
export class Created {
  constructor(readonly body: unknown) {}
}
export const created = (body: unknown) => new Created(body);

// DB CHECK 제약과 같은 값(db/migrations 0001)
export const ACCOUNT_TYPES = ['brokerage', 'isa', 'pension_savings', 'irp', 'bank', 'crypto_exchange', 'other'] as const;
export const ASSET_CLASSES = ['kr_stock', 'global_stock', 'kr_etf', 'global_etf', 'bond', 'cash_equivalent', 'crypto', 'other'] as const;
export const TXN_TYPES = [
  'deposit', 'withdraw', 'opening_balance', 'buy', 'sell', 'dividend', 'interest', 'fee', 'tax', 'fx_exchange',
  'transfer_in', 'transfer_out', 'split', 'product_open', 'product_mature',
] as const;

const ACCOUNT_COLS =
  'id::text as id, name, institution, account_type, base_currency, fractional_allowed, is_active, memo, ' +
  'created_at::text as created_at, updated_at::text as updated_at';
const ASSET_COLS =
  'id::text as id, name, symbol, exchange, currency, asset_class, quantity_decimals, is_manual_valuation, meta, instrument_id, ' +
  'created_at::text as created_at, updated_at::text as updated_at';
const TXN_COLS =
  'id::text as id, account_id::text as account_id, asset_id::text as asset_id, txn_type, trade_date::text as trade_date, ' +
  'settle_date::text as settle_date, quantity::text as quantity, price::text as price, currency, ' +
  'gross_amount::text as gross_amount, fee::text as fee, tax::text as tax, fx_rate::text as fx_rate, fx_rate_kind, ' +
  'counter_currency, counter_amount::text as counter_amount, split_ratio::text as split_ratio, memo, ' +
  'created_at::text as created_at, updated_at::text as updated_at';
const TXN_VALUES =
  '$1::uuid, $2::uuid, $3, $4::date, $5::date, $6::numeric, $7::numeric, $8, $9::numeric, $10::numeric, $11::numeric, ' +
  '$12::numeric, $13, $14, $15::numeric, $16::numeric, $17';

/** 모든 SQL(EXPLAIN 정적 검증 시험에서도 쓴다) */
export const SQL = {
  listAccounts: `select ${ACCOUNT_COLS} from account order by created_at`,
  insertAccount:
    'insert into account (name, institution, account_type, base_currency, fractional_allowed, is_active, memo) ' +
    `values ($1, $2, $3, $4, $5, $6, $7) returning ${ACCOUNT_COLS}`,
  updateAccount:
    'update account set name = $2, institution = $3, account_type = $4, base_currency = $5, fractional_allowed = $6, ' +
    `is_active = $7, memo = $8 where id = $1::uuid returning ${ACCOUNT_COLS}`,
  deleteAccount: 'delete from account where id = $1::uuid returning id::text as id',

  listAssets: `select ${ASSET_COLS} from asset order by asset_class, name`,
  insertAsset:
    'insert into asset (name, symbol, exchange, currency, asset_class, quantity_decimals, is_manual_valuation, meta) ' +
    `values ($1, $2, $3, $4, $5, $6, $7, $8::jsonb) returning ${ASSET_COLS}`,
  updateAsset:
    'update asset set name = $2, symbol = $3, exchange = $4, currency = $5, asset_class = $6, quantity_decimals = $7, ' +
    // meta 는 이 양식이 다루는 키만 바꾸고 나머지(target_weight 등)는 보존
    "is_manual_valuation = $8, meta = (coalesce(meta, '{}'::jsonb) - 'country' - 'memo' - 'default_account_id') || $9::jsonb " +
    `where id = $1::uuid returning ${ASSET_COLS}`,
  deleteAsset: 'delete from asset where id = $1::uuid returning id::text as id',

  listTxns:
    `select ${TXN_COLS} from txn where deleted_at is null ` +
    'and ($1::uuid is null or account_id = $1::uuid) and ($2::uuid is null or asset_id = $2::uuid) ' +
    'order by trade_date desc, created_at desc limit $3::int',
  insertTxn:
    'insert into txn (account_id, asset_id, txn_type, trade_date, settle_date, quantity, price, currency, gross_amount, ' +
    'fee, tax, fx_rate, fx_rate_kind, counter_currency, counter_amount, split_ratio, memo) ' +
    `values (${TXN_VALUES}) returning ${TXN_COLS}`,
  updateTxn:
    'update txn set account_id = $2::uuid, asset_id = $3::uuid, txn_type = $4, trade_date = $5::date, settle_date = $6::date, ' +
    'quantity = $7::numeric, price = $8::numeric, currency = $9, gross_amount = $10::numeric, fee = $11::numeric, ' +
    'tax = $12::numeric, fx_rate = $13::numeric, fx_rate_kind = $14, counter_currency = $15, counter_amount = $16::numeric, ' +
    `split_ratio = $17::numeric, memo = $18 where id = $1::uuid and deleted_at is null returning ${TXN_COLS}`,
  // 거래는 삭제 표시만(원본·수정 이력 보존, mb_api 에는 DELETE 권한이 없다)
  deleteTxn: 'update txn set deleted_at = now() where id = $1::uuid and deleted_at is null returning id::text as id',

  latestPrices:
    'select distinct on (asset_id) asset_id::text as asset_id, price_date::text as price_date, close::text as close, ' +
    'currency, price_kind, source_id, as_of::text as as_of, fetched_at::text as fetched_at from price_daily order by asset_id, price_date desc, fetched_at desc',
  // 사용자가 확인한 가격(source_id = manual, 0006 의 data_source 행 필요)
  upsertManualPrice:
    "insert into price_daily (asset_id, price_date, close, currency, price_kind, source_id, as_of) " +
    "values ($1::uuid, $2::date, $3::numeric, $4, 'close', 'manual', now()) " +
    'on conflict (asset_id, price_date, source_id) do update set close = excluded.close, currency = excluded.currency, ' +
    'as_of = excluded.as_of, fetched_at = now() ' +
    'returning asset_id::text as asset_id, price_date::text as price_date, close::text as close, currency, source_id',
  latestFx:
    "select distinct on (base) base, rate_date::text as rate_date, rate::text as rate, source_id, as_of::text as as_of from fx_daily " +
    "where quote = 'KRW' order by base, rate_date desc, fetched_at desc",

  // 이력(Phase 7-1). 같은 날 여러 출처가 있으면 직접 입력(manual)을 먼저, 그다음 최근 수집분 하나만.
  // 가격은 사용자 표(RLS), 환율·출처는 공용 표(사용자 정보 없음). 없는 날은 만들지 않는다.
  priceHistory:
    'select * from (select distinct on (asset_id, price_date) asset_id::text as asset_id, price_date::text as price_date, ' +
    'close::text as close, currency, price_kind, source_id, as_of::text as as_of, fetched_at::text as fetched_at from price_daily ' +
    'where ($1::uuid is null or asset_id = $1::uuid) and price_date between $2::date and $3::date ' +
    "order by asset_id, price_date, (source_id = 'manual') desc, fetched_at desc) h order by price_date, asset_id limit $4",
  fxHistory:
    'select * from (select distinct on (base, rate_date) base, rate_date::text as rate_date, rate::text as rate, source_id, ' +
    "as_of::text as as_of from fx_daily where quote = 'KRW' and ($1::text is null or base = $1::text) " +
    'and rate_date between $2::date and $3::date order by base, rate_date, fetched_at desc) h order by rate_date, base limit $4',
  listSources: 'select id, name, kind, url, terms_note from data_source order by id',
  autoLatestPrices:
    'select distinct on (a.id, p.source_id) a.id::text as asset_id, p.instrument_id, p.price_date::text as price_date, ' +
    'p.close::text as close, p.currency::text as currency, p.source_id, p.as_of::text as as_of, p.fetched_at::text as fetched_at ' +
    'from asset a join instrument_price_daily p on p.instrument_id = a.instrument_id ' +
    'order by a.id, p.source_id, p.price_date desc, p.fetched_at desc',
  autoPriceHistory:
    'select a.id::text as asset_id, p.instrument_id, p.price_date::text as price_date, p.close::text as close, ' +
    'p.currency::text as currency, p.source_id, p.as_of::text as as_of, p.fetched_at::text as fetched_at ' +
    'from asset a join instrument_price_daily p on p.instrument_id = a.instrument_id ' +
    'where p.price_date between $1::date and $2::date order by p.price_date, a.id, p.source_id limit $3',
} as const;

const q = (text: string, params: unknown[] = []): Statement => ({ text, params });
const one = (rows: Rows | undefined): Record<string, unknown> => {
  const r = rows?.[0];
  if (!r) throw new ApiError('not_found');
  return r;
};
function pathId(ctx: Ctx): string {
  const v = ctx.params.id;
  if (!isUuid(v)) throw invalid('id');
  return v.toLowerCase();
}

// ───────────── 계좌 ─────────────
function accountParams(b: Body): unknown[] {
  return [
    text(b, 'name', { required: true, max: 60 }),
    text(b, 'institution', { required: true, max: 60 }),
    oneOf(b, 'account_type', ACCOUNT_TYPES, { required: true }),
    currency(b, 'base_currency') ?? 'KRW',
    bool(b, 'fractional_allowed', false),
    bool(b, 'is_active', true),
    text(b, 'memo', { max: 500 }),
  ];
}
export const listAccounts = async (c: Ctx) => ({ items: (await runAsUser(c.db, c.id, [q(SQL.listAccounts)]))[0] });
export const createAccount = async (c: Ctx) =>
  created({ item: one((await runAsUser(c.db, c.id, [q(SQL.insertAccount, accountParams(c.body))], 'write'))[0]) });
export const updateAccount = async (c: Ctx) =>
  ({ item: one((await runAsUser(c.db, c.id, [q(SQL.updateAccount, [pathId(c), ...accountParams(c.body)])], 'write'))[0]) });
export const deleteAccount = async (c: Ctx) =>
  ({ deleted: one((await runAsUser(c.db, c.id, [q(SQL.deleteAccount, [pathId(c)])], 'delete'))[0]).id });

// ───────────── 자산 ─────────────
function assetParams(b: Body): unknown[] {
  const assetClass = oneOf(b, 'asset_class', ASSET_CLASSES, { required: true })!;
  const meta = b.meta === undefined || b.meta === null ? {} : b.meta;
  if (typeof meta !== 'object' || Array.isArray(meta)) throw invalid('meta');
  const m = meta as Body;
  const cleanMeta = Object.fromEntries(
    Object.entries({
      country: text(m, 'country', { max: 40 }),
      memo: text(m, 'memo', { max: 500 }),
      default_account_id: uuid(m, 'default_account_id'),
    }).filter(([, v]) => v !== null),
  );
  return [
    text(b, 'name', { required: true, max: 100 }),
    text(b, 'symbol', { max: 40 }),
    text(b, 'exchange', { max: 40 }),
    currency(b, 'currency', { required: true }),
    assetClass,
    int(b, 'quantity_decimals', { min: 0, max: 18, fallback: assetClass === 'crypto' ? 8 : 0 }),
    bool(b, 'is_manual_valuation', false),
    JSON.stringify(cleanMeta),
  ];
}
export const listAssets = async (c: Ctx) => ({ items: (await runAsUser(c.db, c.id, [q(SQL.listAssets)]))[0] });
export const createAsset = async (c: Ctx) =>
  created({ item: one((await runAsUser(c.db, c.id, [q(SQL.insertAsset, assetParams(c.body))], 'write'))[0]) });
export const updateAsset = async (c: Ctx) =>
  ({ item: one((await runAsUser(c.db, c.id, [q(SQL.updateAsset, [pathId(c), ...assetParams(c.body)])], 'write'))[0]) });
export const deleteAsset = async (c: Ctx) =>
  ({ deleted: one((await runAsUser(c.db, c.id, [q(SQL.deleteAsset, [pathId(c)])], 'delete'))[0]).id });

// ───────────── 거래 ─────────────
const NEEDS_ASSET_QTY_PRICE = new Set(['buy', 'sell', 'opening_balance']);
const NEEDS_GROSS = new Set(['deposit', 'withdraw', 'dividend', 'interest', 'fee', 'tax', 'fx_exchange']);

/** 유형별 필수 항목(DB 제약 txn_*_fields 와 같은 규칙)을 먼저 검사해 어느 칸이 틀렸는지 알려 준다 */
export function txnParams(b: Body): unknown[] {
  const type = oneOf(b, 'txn_type', TXN_TYPES, { required: true })!;
  const accountId = uuid(b, 'account_id', { required: true });
  const assetId = uuid(b, 'asset_id', { required: NEEDS_ASSET_QTY_PRICE.has(type) || type === 'split' });
  const tradeDate = date(b, 'trade_date', { required: true })!;
  const settleDate = date(b, 'settle_date');
  if (settleDate && settleDate < tradeDate) throw invalid('settle_date');
  const quantity = decimal(b, 'quantity', { required: NEEDS_ASSET_QTY_PRICE.has(type), positive: true });
  const price = decimal(b, 'price', { required: NEEDS_ASSET_QTY_PRICE.has(type) });
  const cur = currency(b, 'currency', { required: true })!;
  const gross = decimal(b, 'gross_amount', { required: NEEDS_GROSS.has(type), positive: NEEDS_GROSS.has(type) });
  const fee = decimal(b, 'fee', {}) ?? '0';
  const tax = decimal(b, 'tax', {}) ?? '0';
  let fxRate = decimal(b, 'fx_rate', { positive: true, maxInt: 14, maxFrac: 10 });
  let fxKind = oneOf(b, 'fx_rate_kind', ['actual', 'reference_estimate', 'none'] as const, { fallback: 'none' })!;
  if (cur === 'KRW') {
    fxRate = null;
    fxKind = 'none';
  } else if (type !== 'split') {
    if (!fxRate) throw invalid('fx_rate');
    if (fxKind === 'none') throw invalid('fx_rate_kind');
  }
  let counterCurrency: string | null = null;
  let counterAmount: string | null = null;
  if (type === 'fx_exchange') {
    counterCurrency = currency(b, 'counter_currency', { required: true });
    if (counterCurrency === cur) throw invalid('counter_currency');
    counterAmount = decimal(b, 'counter_amount', { required: true, positive: true });
  }
  const splitRatio = type === 'split' ? decimal(b, 'split_ratio', { required: true, positive: true, maxInt: 14, maxFrac: 10 }) : null;
  return [
    accountId, assetId, type, tradeDate, settleDate, quantity, price, cur, gross, fee, tax,
    fxRate, fxKind, counterCurrency, counterAmount, splitRatio, text(b, 'memo', { max: 500 }),
  ];
}
export async function listTxns(c: Ctx) {
  const accountId = c.query.get('account_id');
  const assetId = c.query.get('asset_id');
  if (accountId !== null && !isUuid(accountId)) throw invalid('account_id');
  if (assetId !== null && !isUuid(assetId)) throw invalid('asset_id');
  const limitRaw = c.query.get('limit');
  const limit = limitRaw === null ? 1000 : Number(limitRaw);
  if (!Number.isInteger(limit) || limit < 1 || limit > 5000) throw invalid('limit');
  return { items: (await runAsUser(c.db, c.id, [q(SQL.listTxns, [accountId, assetId, limit])]))[0] };
}
function pending(p: unknown[]): PendingTxn {
  return {
    accountId: p[0] as string,
    assetId: (p[1] as string | null) ?? null,
    type: p[2] as string,
    tradeDate: p[3] as string,
    quantity: (p[5] as string | null) ?? null,
    splitRatio: (p[15] as string | null) ?? null,
  };
}

/** 추가: 수량을 줄이는 거래(매도·이체 출고·분할)만 보유 수량 검사 */
export async function createTxn(c: Ctx) {
  const p = txnParams(c.body);
  const n = pending(p);
  if ((n.type === 'sell' || n.type === 'transfer_out' || n.type === 'split') && n.assetId) {
    await assertHoldings(c.db, c.id, { pairs: [[n.accountId, n.assetId]], next: n });
  }
  return created({ item: one((await runAsUser(c.db, c.id, [q(SQL.insertTxn, p)], 'write'))[0]) });
}

/** 수정: 이전·이후 계좌×자산 모두 검사(매수 수량을 줄이거나 날짜를 옮겨 이후 매도가 보유를 넘는 경우 포함) */
export async function updateTxn(c: Ctx) {
  const txnId = pathId(c);
  const p = txnParams(c.body);
  const n = pending(p);
  const old = await existingTxn(c.db, c.id, txnId);
  const pairs: [string, string][] = [];
  if (isPositionType(old.txn_type) && old.asset_id) pairs.push([old.account_id, old.asset_id]);
  if (isPositionType(n.type) && n.assetId) pairs.push([n.accountId, n.assetId]);
  await assertHoldings(c.db, c.id, { replaceId: txnId, replaceCreatedAt: old.created_at, pairs, next: n });
  return { item: one((await runAsUser(c.db, c.id, [q(SQL.updateTxn, [txnId, ...p])], 'write'))[0]) };
}

/** 삭제(표시): 매수 등을 지워 이후 매도가 보유를 넘게 되면 거부 */
export async function deleteTxn(c: Ctx) {
  const txnId = pathId(c);
  const old = await existingTxn(c.db, c.id, txnId);
  if (isPositionType(old.txn_type) && old.asset_id) {
    await assertHoldings(c.db, c.id, { replaceId: txnId, pairs: [[old.account_id, old.asset_id]] });
  }
  return { deleted: one((await runAsUser(c.db, c.id, [q(SQL.deleteTxn, [txnId])], 'write'))[0]).id };
}

// ───────────── 시세·환율 ─────────────
export const latestPrices = async (c: Ctx) => ({ items: (await runAsUser(c.db, c.id, [q(SQL.latestPrices)]))[0] });
export async function putManualPrice(c: Ctx) {
  const params = [
    uuid(c.body, 'asset_id', { required: true }),
    date(c.body, 'price_date', { required: true }),
    decimal(c.body, 'close', { required: true, positive: true }),
    currency(c.body, 'currency', { required: true }),
  ];
  return { item: one((await runAsUser(c.db, c.id, [q(SQL.upsertManualPrice, params)], 'write'))[0]) };
}
export const latestFx = async (c: Ctx) => ({ items: (await runAsUser(c.db, c.id, [q(SQL.latestFx)]))[0] });

// ───────────── 이력(Phase 7-1) ─────────────
const HISTORY_MAX = 20000;
const DAY_MS = 86_400_000;
/** from·to(YYYY-MM-DD, 기본: 오늘까지 3년), limit(기본·최대 20,000). 기간은 최대 15년 */
function historyRange(c: Ctx): { from: string; to: string; limit: number } {
  const b = Object.fromEntries(c.query);
  const to = date(b, 'to') ?? new Date().toISOString().slice(0, 10);
  const from = date(b, 'from') ?? new Date(Date.parse(to) - 3 * 365 * DAY_MS).toISOString().slice(0, 10);
  if (from > to) throw invalid('from');
  if (Date.parse(to) - Date.parse(from) > 15 * 366 * DAY_MS) throw invalid('from');
  const raw = c.query.get('limit');
  if (raw !== null && !/^\d{1,6}$/.test(raw)) throw invalid('limit');
  const limit = int({ limit: raw === null ? undefined : Number(raw) }, 'limit', { min: 1, max: HISTORY_MAX, fallback: HISTORY_MAX });
  return { from, to, limit };
}
const historyBody = (r: { from: string; to: string; limit: number }, items: Rows | undefined) => ({
  from: r.from,
  to: r.to,
  items: items ?? [],
  truncated: (items?.length ?? 0) >= r.limit,
});

/** GET /prices/history?asset_id&from&to&limit — 사용자 자산의 날짜별 가격(직접 입력, 이후 수집분) */
export async function priceHistory(c: Ctx) {
  const assetId = uuid(Object.fromEntries(c.query), 'asset_id');
  const r = historyRange(c);
  const [rows] = await runAsUser(c.db, c.id, [q(SQL.priceHistory, [assetId, r.from, r.to, r.limit])]);
  return { asset_id: assetId, ...historyBody(r, rows) };
}
/** GET /fx/history?currency&from&to&limit — 통화별 원화 기준 환율(공용 fx_daily) */
export async function fxHistory(c: Ctx) {
  const cur = currency(Object.fromEntries(c.query), 'currency');
  if (cur === 'KRW') throw invalid('currency');
  const r = historyRange(c);
  const [rows] = await runAsUser(c.db, c.id, [q(SQL.fxHistory, [cur, r.from, r.to, r.limit])]);
  return { currency: cur, ...historyBody(r, rows) };
}
/** GET /sources — 데이터 출처와 이용 조건(공용) */
export const listSources = async (c: Ctx) => ({ items: (await runAsUser(c.db, c.id, [q(SQL.listSources)]))[0] });

/** GET /history?from&to — 성과 분석용 묶음: 전체 가격·환율 이력·출처를 한 트랜잭션으로 */
export async function history(c: Ctx) {
  const r = historyRange(c);
  const [prices, fx, sources, auto] = await runAsUser(c.db, c.id, [
    q(SQL.priceHistory, [null, r.from, r.to, r.limit]),
    q(SQL.fxHistory, [null, r.from, r.to, r.limit]),
    q(SQL.listSources),
    q(SQL.autoPriceHistory, [r.from, r.to, r.limit]),
  ]);
  return {
    from: r.from,
    to: r.to,
    prices: prices ?? [],
    fx: fx ?? [],
    sources: sources ?? [],
    prices_truncated: (prices?.length ?? 0) >= r.limit,
    fx_truncated: (fx?.length ?? 0) >= r.limit,
    auto_prices: auto ?? [],
    auto_truncated: (auto?.length ?? 0) >= r.limit,
  };
}

/** 포트폴리오 계산에 필요한 전부를 한 트랜잭션(한 번의 HTTP 요청)으로. 계산은 앱(Dart)이 한다. */
export async function portfolio(c: Ctx) {
  const [accounts, assets, txns, prices, fx, auto] = await runAsUser(c.db, c.id, [
    q(SQL.listAccounts),
    q(SQL.listAssets),
    q(SQL.listTxns, [null, null, 5000]),
    q(SQL.latestPrices),
    q(SQL.latestFx),
    q(SQL.autoLatestPrices),
  ]);
  // prices = 직접 입력(기존 그대로), auto_prices = 연결된 공용 종목의 자동 시세(출처별 최신). 선택은 앱이 한 규칙으로 한다
  return { accounts, assets, txns, prices, fx, auto_prices: auto ?? [], txns_truncated: (txns?.length ?? 0) >= 5000 };
}
