// 공용 종목 등록·관리(수집 Worker 관리자 경로 전용, mb_ingest 연결). 사용자 API 에는 없다.
//
// 종목 id = "<거래소>:<기본 기호>"(예: KRX:005930, NASDAQ:AAPL, NYSE:BRK.B, UPBIT:KRW-BTC).
//   - 거래소에서 국가·통화가 정해진다(국가·거래소 열이 따로 없으므로 id 접두어로 관리, 문서 참고).
//   - 기본 기호는 거래소 공식 표기다. 공급자 표기(Tiingo 의 BRK-B 등)는 source_symbol·alt_symbols 에만 둔다(기본 기호를 덮어쓰지 않음).
// 검증: 필수 값, 거래소별 통화 일치, 종류, 출처, 출처별 기호 형식, 대체 출처 기호, 같은 (출처, 기호) 중복.
import { ApiError } from '../errors';
import { type Body, invalid, text } from '../validate';

export interface ExchangeRule {
  country: string;
  currency: string;
  kinds: string[];
  sources: string[]; // 기본 출처로 쓸 수 있는 것
  alt: string[]; // 대체 출처
  symbol: RegExp; // 기본 기호(거래소 표기)
}
export const EXCHANGES: Record<string, ExchangeRule> = {
  KRX: { country: 'KR', currency: 'KRW', kinds: ['stock', 'etf', 'bond', 'other'], sources: ['datagokr', 'krx'], alt: ['datagokr', 'krx'], symbol: /^[0-9A-Z]{6}$/ },
  NASDAQ: { country: 'US', currency: 'USD', kinds: ['stock', 'etf'], sources: ['tiingo'], alt: ['massive'], symbol: /^[A-Z][A-Z0-9.]{0,9}$/ },
  NYSE: { country: 'US', currency: 'USD', kinds: ['stock', 'etf', 'bond'], sources: ['tiingo'], alt: ['massive'], symbol: /^[A-Z][A-Z0-9.]{0,9}$/ },
  ARCA: { country: 'US', currency: 'USD', kinds: ['etf'], sources: ['tiingo'], alt: ['massive'], symbol: /^[A-Z][A-Z0-9.]{0,9}$/ }, // NYSE Arca
  AMEX: { country: 'US', currency: 'USD', kinds: ['stock', 'etf'], sources: ['tiingo'], alt: ['massive'], symbol: /^[A-Z][A-Z0-9.]{0,9}$/ }, // NYSE American
  BATS: { country: 'US', currency: 'USD', kinds: ['etf'], sources: ['tiingo'], alt: ['massive'], symbol: /^[A-Z][A-Z0-9.]{0,9}$/ }, // Cboe BZX(ETF)
  UPBIT: { country: 'KR', currency: 'KRW', kinds: ['crypto'], sources: ['upbit'], alt: [], symbol: /^KRW-[A-Z0-9]{1,10}$/ },
};
/** 거래소 공식 기호 → 공급자 표기(따로 주지 않았을 때). 공식 기호(id)는 바꾸지 않는다 */
export function defaultSourceSymbol(sourceId: string, symbol: string): string {
  if (sourceId === 'tiingo') return symbol.replace(/\./g, '-'); // BRK.B → BRK-B
  return symbol; // datagokr·krx·massive·upbit 는 공식 표기와 같다
}

/** 출처별 기호 형식(공급자 표기) */
export const SOURCE_SYMBOL: Record<string, RegExp> = {
  datagokr: /^[0-9A-Z]{6}$/,
  krx: /^[0-9A-Z]{6}$/,
  tiingo: /^[A-Z][A-Z0-9-]{0,9}$/, // 점 대신 하이픈(BRK-B)
  massive: /^[A-Z][A-Z0-9.]{0,9}$/, // 점(BRK.B)
  upbit: /^KRW-[A-Z0-9]{1,10}$/,
};

export interface InstrumentInput {
  id: string;
  name: string;
  kind: string;
  currency: string;
  source_id: string;
  source_symbol: string;
  alt_symbols: Record<string, string>;
}

export function parseId(id: unknown): { exchange: string; symbol: string; rule: ExchangeRule } {
  if (typeof id !== 'string') throw invalid('id');
  const m = /^([A-Z]+):(.+)$/.exec(id);
  const rule = m ? EXCHANGES[m[1]!] : undefined;
  if (!m || !rule || !rule.symbol.test(m[2]!)) throw invalid('id');
  return { exchange: m[1]!, symbol: m[2]!, rule };
}

function altSymbols(v: unknown, rule: ExchangeRule, sourceId: string): Record<string, string> {
  if (v === undefined || v === null) return {};
  if (typeof v !== 'object' || Array.isArray(v)) throw invalid('alt_symbols');
  const out: Record<string, string> = {};
  for (const [k, s] of Object.entries(v as Body)) {
    if (!rule.alt.includes(k) || k === sourceId || typeof s !== 'string' || !SOURCE_SYMBOL[k]?.test(s)) throw invalid('alt_symbols');
    out[k] = s;
  }
  return out;
}

/** 등록 입력 검증. 거래소에서 통화를 정하고, 통화를 따로 주면 같아야 한다 */
export function validateInstrument(b: Body): InstrumentInput {
  const exchange = typeof b.exchange === 'string' ? b.exchange.trim().toUpperCase() : '';
  const rule = EXCHANGES[exchange];
  if (!rule) throw invalid('exchange');
  const symbol = typeof b.symbol === 'string' ? b.symbol.trim().toUpperCase() : '';
  if (!rule.symbol.test(symbol)) throw invalid('symbol');
  const name = text(b, 'name', { required: true, max: 100 })!;
  const kind = typeof b.kind === 'string' ? b.kind : '';
  if (!rule.kinds.includes(kind)) throw invalid('kind');
  if (b.currency !== undefined && b.currency !== rule.currency) throw new ApiError('invalid_input', 'currency_mismatch', 'currency');
  const sourceId = typeof b.source_id === 'string' ? b.source_id : '';
  if (!rule.sources.includes(sourceId)) throw invalid('source_id');
  const sourceSymbol =
    typeof b.source_symbol === 'string' && b.source_symbol.trim() !== '' ? b.source_symbol.trim().toUpperCase() : defaultSourceSymbol(sourceId, symbol);
  if (!SOURCE_SYMBOL[sourceId]!.test(sourceSymbol)) throw invalid('source_symbol');
  return {
    id: `${exchange}:${symbol}`,
    name,
    kind,
    currency: rule.currency,
    source_id: sourceId,
    source_symbol: sourceSymbol,
    alt_symbols: altSymbols(b.alt_symbols, rule, sourceId),
  };
}

/** 수정 입력: 이름·활성·대체 기호만(id·통화·출처는 바꾸지 않음 — 이력과 어긋나지 않게) */
export function validatePatch(id: string, b: Body, currentSource: string): { name: string | null; is_active: boolean | null; alt_symbols: Record<string, string> | null } {
  const { rule } = parseId(id);
  for (const k of ['id', 'currency', 'kind', 'source_id', 'source_symbol', 'exchange', 'symbol']) {
    if (b[k] !== undefined) throw invalid(k);
  }
  if (b.is_active !== undefined && typeof b.is_active !== 'boolean') throw invalid('is_active');
  return {
    name: text(b, 'name', { max: 100 }),
    is_active: (b.is_active as boolean | undefined) ?? null,
    alt_symbols: b.alt_symbols === undefined ? null : altSymbols(b.alt_symbols, rule, currentSource),
  };
}

const COLS = 'id, name, kind, currency::text as currency, source_id, source_symbol, alt_symbols, is_active, created_at::text as created_at';
export const REGISTRY_SQL = {
  search:
    `select ${COLS} from instrument where ($1::text is null or id ilike '%' || $1 || '%' or name ilike '%' || $1 || '%' ` +
    "or source_symbol ilike '%' || $1 || '%' or alt_symbols::text ilike '%' || $1 || '%') order by id limit $2",
  get: `select ${COLS} from instrument where id = $1`,
  // 같은 (출처, 기호)나 같은 대체 기호가 이미 있으면 0행(중복 방지). id 중복은 기본키 충돌(23505)
  insert:
    'insert into instrument (id, name, kind, currency, source_id, source_symbol, alt_symbols) ' +
    'select $1, $2, $3, $4, $5, $6, $7::jsonb where not exists (select 1 from instrument where (source_id = $5 and source_symbol = $6) ' +
    'or alt_symbols ->> $5 = $6 or exists (select 1 from jsonb_each_text($7::jsonb) e where instrument.alt_symbols ->> e.key = e.value ' +
    `or (instrument.source_id = e.key and instrument.source_symbol = e.value))) returning ${COLS}`,
  update:
    'update instrument set name = coalesce($2, name), is_active = coalesce($3, is_active), alt_symbols = coalesce($4::jsonb, alt_symbols) ' +
    'where id = $1 and ($4::jsonb is null or not exists (select 1 from instrument o, jsonb_each_text($4::jsonb) e where o.id <> $1 ' +
    `and (o.alt_symbols ->> e.key = e.value or (o.source_id = e.key and o.source_symbol = e.value)))) returning ${COLS}`,
  runs: 'select id, job, started_at::text as started_at, finished_at::text as finished_at, status, rows, error from ingest_log order by id desc limit $1',
} as const;
