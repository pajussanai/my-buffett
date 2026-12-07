// 수집 저장 SQL(mb_ingest 역할 전용 — 공용 표만 읽고 쓴다. 사용자 표 권한 없음).
// 0007 적용 전에는 instrument·instrument_price_daily 가 없으므로 이 SQL 은 실행하지 않는다(설계·시험용).
//
// 원칙
// - 실패한 수집은 아무것도 쓰지 않는다(이전 정상 시세 보존).
// - 같은 (종목, 날짜, 출처)가 이미 있으면 값이 달라졌을 때만 갱신(공급자 정정 반영). 같으면 그대로(중복 수집 무해).
// - 사용자가 직접 입력한 가격(price_daily, source 'manual')은 다른 표라 건드리지 않는다.
// - 실행 기록은 ingest_log. 같은 작업이 동시에 두 번 돌지 않도록 'running' 행은 작업당 하나(0007 부분 고유 색인).
import type { FxQuote, PriceQuote } from './providers';

export const INGEST_SQL = {
  activeInstruments:
    "select id, currency::text as currency, kind, source_id, source_symbol from instrument where is_active order by id",
  previousPrices:
    'select distinct on (instrument_id) instrument_id as key, price_date::text as date, close::text as value ' +
    'from instrument_price_daily where instrument_id = any($1::text[]) and price_date < $2::date ' +
    'order by instrument_id, price_date desc',
  previousFx:
    "select distinct on (base) base::text as key, rate_date::text as date, rate::text as value from fx_daily " +
    "where quote = 'KRW' and base = any($1::text[]) and rate_date < $2::date order by base, rate_date desc",
  upsertPrices:
    'insert into instrument_price_daily (instrument_id, price_date, close, currency, source_id, as_of) ' +
    'select x.instrument_id, x.price_date, x.close, x.currency, x.source_id, x.as_of ' +
    'from jsonb_to_recordset($1::jsonb) as x(instrument_id text, price_date date, close numeric, currency text, source_id text, as_of timestamptz) ' +
    'on conflict (instrument_id, price_date, source_id) do update set close = excluded.close, as_of = excluded.as_of, fetched_at = now() ' +
    'where instrument_price_daily.close is distinct from excluded.close',
  upsertFx:
    "insert into fx_daily (base, quote, rate_date, rate, source_id, as_of) " +
    "select x.base, 'KRW', x.rate_date, x.rate, x.source_id, x.as_of " +
    'from jsonb_to_recordset($1::jsonb) as x(base text, rate_date date, rate numeric, source_id text, as_of timestamptz) ' +
    'on conflict (base, quote, rate_date, source_id) do update set rate = excluded.rate, as_of = excluded.as_of, fetched_at = now() ' +
    'where fx_daily.rate is distinct from excluded.rate',
  // 오래 멈춘 실행(30분)은 실패로 정리한 뒤 시작 기록. 이미 실행 중이면 고유 색인 충돌(23505) → 이번 실행은 건너뜀
  expireStale:
    "update ingest_log set status = 'failed', finished_at = now(), error = 'stale_running' " +
    "where job = $1 and status = 'running' and started_at < now() - interval '30 minutes'",
  startRun: "insert into ingest_log (job, status) values ($1, 'running') returning id",
  finishRun: 'update ingest_log set status = $2, finished_at = now(), rows = $3, error = $4 where id = $1',
} as const;

export function priceRows(qs: PriceQuote[]) {
  return JSON.stringify(
    qs.map((q) => ({ instrument_id: q.instrumentId, price_date: q.date, close: q.close, currency: q.currency, source_id: q.sourceId, as_of: q.asOf })),
  );
}
export function fxRows(qs: FxQuote[]) {
  return JSON.stringify(qs.map((q) => ({ base: q.base, rate_date: q.date, rate: q.rate, source_id: q.sourceId, as_of: q.asOf })));
}

/** 실행 결과 상태: 하나도 못 받으면 failed, 일부만 받으면 partial */
export function runStatus(accepted: number, failed: number): 'ok' | 'partial' | 'failed' {
  if (accepted === 0 && failed > 0) return 'failed';
  return failed > 0 ? 'partial' : 'ok';
}

/** 오류 문구: 인증키·주소를 남기지 않는다(사유 코드와 키 목록만) */
export function errorSummary(items: { key: string; reason: string }[]): string | null {
  if (items.length === 0) return null;
  const by = new Map<string, string[]>();
  for (const i of items) by.set(i.reason, [...(by.get(i.reason) ?? []), i.key]);
  return [...by].map(([r, ks]) => `${r}: ${ks.slice(0, 10).join(',')}${ks.length > 10 ? ` 외 ${ks.length - 10}` : ''}`).join('; ').slice(0, 1000);
}
