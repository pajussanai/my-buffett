// 사용자 자산 ↔ 공용 종목 연결 API(Phase 7-3.2, mb_api). 공용 종목은 읽기만 한다(mb_api 는 instrument 에 SELECT 권한만).
// 연결은 asset.instrument_id 한 열만 바꾸고, 본인 자산만(RLS) 바꿀 수 있다. 다른 사용자 자산은 0행 → 404.
// 연결 조건: 종목이 있고 활성, 통화가 자산 통화와 같음, 종류가 자산 유형과 맞음, 본인의 다른 자산이 이미 같은 종목에 연결돼 있지 않음.
// 이 조건은 UPDATE 문 안에서 한 번에 검사한다(검사와 변경 사이에 끼어들 틈이 없게). 거부 이유는 같은 트랜잭션의 진단 조회로 알려 준다.
import { runAsUser, type Statement } from './db';
import { ApiError } from './errors';
import type { Ctx } from './resources';
import { invalid, isUuid, oneOf } from './validate';

/** 자산 유형 → 연결 가능한 공용 종목 종류 */
export const KIND_FOR_CLASS: Record<string, string[]> = {
  kr_stock: ['stock'],
  global_stock: ['stock'],
  kr_etf: ['etf'],
  global_etf: ['etf'],
  bond: ['bond', 'etf'],
  crypto: ['crypto'],
  other: ['other', 'stock', 'etf', 'bond'],
  cash_equivalent: [],
};
const KIND_SQL = Object.entries(KIND_FOR_CLASS)
  .map(([c, ks]) => `when '${c}' then array[${ks.map((k) => `'${k}'`).join(',') || ''}]::text[]`)
  .join(' ');
const INSTRUMENT_ID = /^[A-Z0-9]+:[A-Za-z0-9._-]{1,40}$/;
const INSTRUMENT_COLS =
  'i.id, i.name, i.kind, i.currency::text as currency, i.source_id, i.source_symbol, i.alt_symbols, i.is_active';

export const INSTRUMENT_SQL = {
  search:
    `select ${INSTRUMENT_COLS} from instrument i where i.is_active ` +
    "and ($1::text is null or i.id ilike '%' || $1 || '%' or i.name ilike '%' || $1 || '%' or i.source_symbol ilike '%' || $1 || '%') " +
    'and ($2::text is null or i.currency = $2) and ($3::text is null or i.kind = $3) order by i.id limit $4',
  assetLink:
    `select a.id::text as asset_id, a.currency::text as asset_currency, a.asset_class, a.instrument_id, ${INSTRUMENT_COLS} ` +
    'from asset a left join instrument i on i.id = a.instrument_id where a.id = $1::uuid',
  link:
    'update asset a set instrument_id = $2 where a.id = $1::uuid and ($2::text is null or (' +
    'exists (select 1 from instrument i where i.id = $2 and i.is_active and i.currency = a.currency ' +
    `and i.kind = any(case a.asset_class ${KIND_SQL} else array[]::text[] end)) ` +
    'and not exists (select 1 from asset o where o.instrument_id = $2 and o.id <> a.id))) ' +
    'returning a.id::text as asset_id, a.instrument_id',
  // 거부 이유 진단(같은 트랜잭션, 변경 전 상태)
  diagnose:
    'select (select count(*) from asset where id = $1::uuid)::int as asset, ' +
    '(select count(*) from instrument where id = $2)::int as instrument, ' +
    '(select bool_and(is_active) from instrument where id = $2) as active, ' +
    '(select i.currency = a.currency from instrument i, asset a where i.id = $2 and a.id = $1::uuid) as currency_ok, ' +
    `(select i.kind = any(case a.asset_class ${KIND_SQL} else array[]::text[] end) from instrument i, asset a where i.id = $2 and a.id = $1::uuid) as kind_ok, ` +
    '(select count(*) from asset o where o.instrument_id = $2 and o.id <> $1::uuid)::int as taken',
} as const;

const q = (text: string, params: unknown[] = []): Statement => ({ text, params });

function assetId(c: Ctx): string {
  const v = c.params.id;
  if (!isUuid(v)) throw invalid('id');
  return v.toLowerCase();
}

/** GET /instruments?q&currency&kind&limit — 연결할 공용 종목 검색(활성만) */
export async function searchInstruments(c: Ctx) {
  const b = Object.fromEntries(c.query);
  const text = b.q?.trim() || null;
  if (text !== null && (text.length > 40 || /[%_\\]/.test(text))) throw invalid('q');
  const cur = b.currency ?? null;
  if (cur !== null && !/^[A-Z]{3}$/.test(cur)) throw invalid('currency');
  const kind = oneOf(b, 'kind', ['stock', 'etf', 'bond', 'crypto', 'other'] as const);
  const raw = b.limit;
  if (raw !== undefined && !/^\d{1,2}$/.test(raw)) throw invalid('limit');
  const limit = raw === undefined ? 30 : Math.min(Math.max(Number(raw), 1), 50);
  const [rows] = await runAsUser(c.db, c.id, [q(INSTRUMENT_SQL.search, [text, cur, kind, limit])]);
  return { items: rows ?? [] };
}

/** GET /assets/:id/instrument — 연결 상태(연결 안 됨이면 instrument: null) */
export async function getAssetInstrument(c: Ctx) {
  const [rows] = await runAsUser(c.db, c.id, [q(INSTRUMENT_SQL.assetLink, [assetId(c)])]);
  const r = rows?.[0];
  if (!r) throw new ApiError('not_found');
  const linked = r.instrument_id !== null && r.instrument_id !== undefined;
  return {
    asset_id: r.asset_id,
    instrument_id: r.instrument_id ?? null,
    instrument: linked && r.id ? { id: r.id, name: r.name, kind: r.kind, currency: r.currency, source_id: r.source_id, source_symbol: r.source_symbol, alt_symbols: r.alt_symbols, is_active: r.is_active } : null,
  };
}

/** PUT /assets/:id/instrument {instrument_id|null} — 연결·변경·해제 */
export async function linkAssetInstrument(c: Ctx) {
  const id = assetId(c);
  const v = c.body.instrument_id;
  if (v !== null && (typeof v !== 'string' || !INSTRUMENT_ID.test(v))) throw invalid('instrument_id');
  const target = v as string | null;
  const [diag, updated] = await runAsUser(
    c.db,
    c.id,
    [q(INSTRUMENT_SQL.diagnose, [id, target]), q(INSTRUMENT_SQL.link, [id, target])],
    'write',
  );
  const row = updated?.[0];
  if (row) return { asset_id: row.asset_id, instrument_id: row.instrument_id ?? null };
  const d = diag?.[0] ?? {};
  if (Number(d.asset) === 0) throw new ApiError('not_found'); // 없는 자산 또는 다른 사용자 자산(RLS)
  if (target !== null) {
    if (Number(d.instrument) === 0) throw new ApiError('not_found', 'instrument', 'instrument_id');
    if (d.active === false) throw new ApiError('conflict', 'instrument_inactive', 'instrument_inactive');
    if (d.currency_ok === false) throw new ApiError('conflict', 'currency_mismatch', 'currency_mismatch');
    if (d.kind_ok === false) throw new ApiError('conflict', 'kind_mismatch', 'kind_mismatch');
    if (Number(d.taken) > 0) throw new ApiError('conflict', 'already_linked', 'already_linked');
  }
  throw new ApiError('conflict', 'link_rejected', 'instrument_id');
}
