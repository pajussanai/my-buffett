// 저장 전 검증: 미래 날짜, 통화 불일치, 같은 묶음 안 중복, 직전 값 대비 비정상 변동. 걸린 값은 저장하지 않고 보고한다.
import type { FxQuote, PriceQuote, Quote, Rejected } from './providers';

export interface InstrumentInfo {
  id: string;
  currency: string;
  kind: 'stock' | 'etf' | 'bond' | 'crypto' | 'other';
}
export interface Previous {
  /** 키(종목 id 또는 통화)별 직전 저장값(기준일 이전 가장 가까운 것) */
  [key: string]: { date: string; value: string } | undefined;
}
export interface Checked {
  accepted: Quote[];
  rejected: { key: string; reason: Rejected['reason'] | 'future_date' | 'suspicious_jump' | 'unknown_instrument'; detail?: string }[];
  duplicates: number;
}

/** 하루 변동 허용 폭(이를 넘으면 사람이 확인할 때까지 보류). 국내 주식 일일 가격제한폭은 ±30% */
const MAX_JUMP: Record<string, number> = { stock: 0.35, etf: 0.35, bond: 0.2, other: 0.5, crypto: 0.6, fx: 0.1 };

const keyOf = (q: Quote) => (q.kind === 'price' ? q.instrumentId : q.base);
const valueOf = (q: Quote) => (q.kind === 'price' ? q.close : q.rate);

export function checkQuotes(quotes: Quote[], opts: { today: string; instruments?: Map<string, InstrumentInfo>; previous?: Previous }): Checked {
  const out: Checked = { accepted: [], rejected: [], duplicates: 0 };
  const seen = new Map<string, Quote>();
  for (const q of quotes) {
    const k = `${keyOf(q)}@${q.date}@${q.sourceId}`;
    if (seen.has(k)) out.duplicates++;
    seen.set(k, q); // 같은 묶음 안 중복은 마지막 값 하나만
  }
  for (const q of seen.values()) {
    const key = keyOf(q);
    if (q.date > opts.today) {
      out.rejected.push({ key, reason: 'future_date', detail: q.date });
      continue;
    }
    let kind = 'fx';
    if (q.kind === 'price') {
      const inst = opts.instruments?.get(q.instrumentId);
      if (!inst) {
        out.rejected.push({ key, reason: 'unknown_instrument' });
        continue;
      }
      if (inst.currency !== q.currency) {
        out.rejected.push({ key, reason: 'currency_mismatch', detail: `${q.currency}≠${inst.currency}` });
        continue;
      }
      kind = inst.kind;
    }
    const prev = opts.previous?.[key];
    // 같은 날 값(공급자 정정)도 저장값과 비교한다 — 큰 정정은 사람이 확인할 때까지 보류
    if (prev && prev.date <= q.date) {
      const change = Math.abs(Number(valueOf(q)) / Number(prev.value) - 1);
      if (change > (MAX_JUMP[kind] ?? 0.5)) {
        out.rejected.push({ key, reason: 'suspicious_jump', detail: `${(change * 100).toFixed(1)}% vs ${prev.date}` });
        continue;
      }
    }
    out.accepted.push(q);
  }
  return out;
}

/** 직전 값 조회용 키 목록 */
export const quoteKeys = (qs: (PriceQuote | FxQuote)[]) => [...new Set(qs.map(keyOf))];

/** 공급자가 준 가장 최근 날짜가 기준일보다 [maxDays] 넘게 오래됐으면 'stale'(저장은 하되 실행 결과에 경고, 앱은 7-1 규칙으로 "오래됨" 표시) */
export function freshness(latest: string | null, today: string, maxDays: number): 'fresh' | 'stale' | 'none' {
  if (!latest) return 'none';
  const days = (Date.parse(today) - Date.parse(latest)) / 86_400_000;
  return days > maxDays ? 'stale' : 'fresh';
}
