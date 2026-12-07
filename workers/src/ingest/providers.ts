// 공급자별 요청 주소와 응답 해석. 네트워크는 여기서 하지 않는다(시험은 모의 응답으로).
// 결과는 "확인된 값"만 담는다. 해석할 수 없는 항목은 이유와 함께 rejected 로 돌려주고 0 이나 추정값을 만들지 않는다.
import { dateText, decimalText, divideText } from './normalize';

export interface PriceQuote {
  kind: 'price';
  instrumentId: string; // 예: UPBIT:KRW-BTC, KRX:005930
  date: string; // 가격 기준일(거래소 기준 영업일)
  close: string;
  currency: string;
  sourceId: string;
  asOf: string; // 데이터 기준 시각(ISO)
}
export interface FxQuote {
  kind: 'fx';
  base: string; // 1 base = rate KRW
  date: string;
  rate: string;
  sourceId: string;
  asOf: string;
}
export type Quote = PriceQuote | FxQuote;
export interface Rejected {
  key: string;
  reason: 'bad_response' | 'bad_value' | 'missing' | 'incomplete' | 'currency_mismatch' | 'auth' | 'quota' | 'not_found';
  detail?: string;
}
export interface Parsed<T extends Quote = Quote> {
  quotes: T[];
  rejected: Rejected[];
  /** 해당 날짜에 자료 없음(주말·휴일) — 오류가 아니다 */
  empty?: boolean;
}

function json(text: string): unknown {
  try {
    return JSON.parse(text);
  } catch {
    return undefined;
  }
}

// ───────────── Frankfurter(ECB 기준 환율, 키 없음) ─────────────
export const FRANKFURTER = 'https://api.frankfurter.dev/v1';
/** 1 base = ? KRW. date 가 없으면 최신, [from,to] 면 기간 */
export function frankfurterUrl(base: string, range?: { from: string; to: string } | { date: string }): string {
  const path = !range ? 'latest' : 'date' in range ? range.date : `${range.from}..${range.to}`;
  return `${FRANKFURTER}/${path}?base=${encodeURIComponent(base)}&symbols=KRW`;
}
/** 응답의 date 를 쓴다(주말을 요청하면 직전 영업일이 온다 — 요청 날짜로 저장하지 않음) */
export function parseFrankfurter(text: string, base: string): Parsed<FxQuote> {
  const j = json(text) as Record<string, any> | undefined;
  const out: Parsed<FxQuote> = { quotes: [], rejected: [] };
  if (!j || typeof j !== 'object' || j.base !== base || Number(j.amount) !== 1 || typeof j.rates !== 'object') {
    out.rejected.push({ key: base, reason: 'bad_response' });
    return out;
  }
  const series: [string, any][] = j.start_date ? Object.entries(j.rates) : [[j.date, j.rates]];
  for (const [d, rates] of series) {
    const date = dateText(d);
    const rate = decimalText(rates?.KRW, 10);
    if (!date || !rate) {
      out.rejected.push({ key: `${base}@${d}`, reason: rate ? 'bad_response' : 'bad_value' });
      continue;
    }
    // ECB 기준 환율은 중부유럽 16:00 고시 — 기준 시각은 그날 15:00 UTC 로 둔다(근사, 문서에 명시)
    out.quotes.push({ kind: 'fx', base, date, rate, sourceId: 'frankfurter', asOf: `${date}T15:00:00Z` });
  }
  return out;
}

// ───────────── 한국수출입은행 현재환율(무료 인증키, 하루 1,000회) ─────────────
// 2025-06 새 도메인 oapi.koreaexim.go.kr. 옛 www 도메인은 2026-04-30 종료(자기 자신으로 302 반복) — 쓰지 않는다.
export const KOREAEXIM = 'https://oapi.koreaexim.go.kr/site/program/financial/exchangeJSON';
/** 인증키는 주소에만 넣고 기록하지 않는다 */
export function koreaeximUrl(authKey: string, date: string): string {
  return `${KOREAEXIM}?authkey=${encodeURIComponent(authKey)}&searchdate=${date.replace(/-/g, '')}&data=AP01`;
}
/** cur_unit 'JPY(100)' 은 100단위 → 1단위로 나눈다. 휴일은 빈 배열(empty) */
export function parseKoreaexim(text: string, date: string, wanted: string[]): Parsed<FxQuote> {
  const j = json(text);
  const out: Parsed<FxQuote> = { quotes: [], rejected: [] };
  if (!Array.isArray(j)) {
    out.rejected.push({ key: 'koreaexim', reason: 'bad_response' });
    return out;
  }
  if (j.length === 0) return { ...out, empty: true };
  const codes = new Set(j.map((r: any) => r?.result));
  if (codes.has(3)) return { ...out, rejected: [{ key: 'koreaexim', reason: 'auth' }] };
  if (codes.has(4)) return { ...out, rejected: [{ key: 'koreaexim', reason: 'quota' }] };
  for (const cur of wanted) {
    const row = j.find((r: any) => typeof r?.cur_unit === 'string' && r.cur_unit.replace(/\(\d+\)/, '').trim() === cur);
    if (!row || row.result !== 1) {
      out.rejected.push({ key: cur, reason: 'missing' });
      continue;
    }
    const raw = decimalText(row.deal_bas_r, 4);
    const unit = Number(/\((\d+)\)/.exec(row.cur_unit)?.[1] ?? '1');
    const rate = raw && unit > 1 ? divideText(raw, unit) : raw;
    if (!rate) {
      out.rejected.push({ key: cur, reason: 'bad_value' });
      continue;
    }
    // 매매기준율은 영업일 오전 11시경 고시(KST)
    out.quotes.push({ kind: 'fx', base: cur, date, rate, sourceId: 'koreaexim', asOf: `${date}T02:00:00Z` });
  }
  return out;
}

// ───────────── Upbit 일봉(키 없음, 초당 10회) ─────────────
export const UPBIT = 'https://api.upbit.com/v1';
export function upbitUrl(market: string, count = 3): string {
  return `${UPBIT}/candles/days?market=${encodeURIComponent(market)}&count=${count}`;
}
/** 일봉은 KST 09:00~다음날 09:00. 끝나지 않은 오늘 봉은 저장하지 않는다(incomplete). KRW 마켓만 */
export function parseUpbitDays(text: string, market: string, now: Date): Parsed<PriceQuote> {
  const j = json(text);
  const out: Parsed<PriceQuote> = { quotes: [], rejected: [] };
  if (!market.startsWith('KRW-')) return { ...out, rejected: [{ key: market, reason: 'currency_mismatch' }] };
  if (!Array.isArray(j)) return { ...out, rejected: [{ key: market, reason: 'bad_response' }] };
  for (const c of j as any[]) {
    const date = dateText(c?.candle_date_time_kst);
    if (c?.market !== market || !date) {
      out.rejected.push({ key: market, reason: 'bad_response' });
      continue;
    }
    // 봉 날짜 D 는 D+1 09:00 KST(= D 24:00 UTC)에 끝난다
    const closesAt = Date.parse(`${date}T00:00:00Z`) + 24 * 3600_000;
    if (now.getTime() < closesAt) {
      out.rejected.push({ key: `${market}@${date}`, reason: 'incomplete' });
      continue;
    }
    const close = decimalText(c.trade_price, 8);
    if (!close) {
      out.rejected.push({ key: `${market}@${date}`, reason: 'bad_value' });
      continue;
    }
    out.quotes.push({ kind: 'price', instrumentId: `UPBIT:${market}`, date, close, currency: 'KRW', sourceId: 'upbit', asOf: new Date(closesAt).toISOString() });
  }
  return out;
}

// ───────────── 공공데이터포털 금융위원회 주식시세정보(무료 인증키, 하루 지연) ─────────────
// 서비스 주소는 data.go.kr 목록(주식 15094808, 증권상품 15094806), 상세기능 이름은 사용자 활용신청 상세의 요청주소 기준(7-3.4c).
// 서비스 주소와 상세기능을 따로 두고 한 번만 잇는다(경로 중복·_V2 중복 방지). 실제 응답 확인은 다음 단계.
export const DATAGOKR_STOCK_SERVICE = 'https://apis.data.go.kr/1160100/GetStockSecuritiesInfoService_V2';
export const DATAGOKR_STOCK_OPERATION = 'getStockPriceInfo_V2';
export const DATAGOKR_ETF_SERVICE = 'https://apis.data.go.kr/1160100/GetSecuritiesProductInfoService_V2';
export const DATAGOKR_ETF_OPERATION = 'getETFPriceInfo_V2';
/** 서비스 주소 + '/' + 상세기능. 앞뒤 '/' 는 하나로 맞추고, 상세기능이 이미 붙은 주소에는 다시 붙이지 않는다 */
export function joinOperation(service: string, operation: string): string {
  const s = service.replace(/\/+$/, '');
  const op = operation.replace(/^\/+/, '');
  return s.endsWith('/' + op) ? s : `${s}/${op}`;
}
export const DATAGOKR_STOCK = joinOperation(DATAGOKR_STOCK_SERVICE, DATAGOKR_STOCK_OPERATION);
export const DATAGOKR_ETF = joinOperation(DATAGOKR_ETF_SERVICE, DATAGOKR_ETF_OPERATION);
/** data.go.kr 은 "일반 인증키(Encoding)"와 "(Decoding)" 두 형태를 준다. Encoding 값을 넣어도 두 번 인코딩되지 않게 한 번 푼다 */
export function normalizeServiceKey(key: string): string {
  const k = key.trim();
  if (!/%[0-9A-Fa-f]{2}/.test(k)) return k;
  try {
    return decodeURIComponent(k);
  } catch {
    return k;
  }
}
/** ETF 는 증권상품 시세, 나머지는 주식 시세. 한 번에 받을 행 수는 기간(영업일 ≤ 달력일)에 맞춘다(1년 백필이 잘리지 않게).
 *  공식 상세기능: beginBasDt 는 "크거나 같은"(포함), endBasDt 는 "작은"(제외) → [from, to] 를 받으려면 endBasDt = to 다음 날 */
export function datagokrUrl(serviceKey: string, code: string, from: string, to: string, kind = 'stock'): string {
  const days = Math.round((Date.parse(to) - Date.parse(from)) / 86_400_000) + 1;
  const endExclusive = new Date(Date.parse(`${to}T00:00:00Z`) + 86_400_000).toISOString().slice(0, 10);
  const q = new URLSearchParams({
    serviceKey: normalizeServiceKey(serviceKey),
    resultType: 'json',
    likeSrtnCd: code,
    beginBasDt: from.replace(/-/g, ''),
    endBasDt: endExclusive.replace(/-/g, ''),
    numOfRows: String(Math.min(1000, Math.max(30, days + 5))),
    pageNo: '1',
  });
  return `${kind === 'etf' ? DATAGOKR_ETF : DATAGOKR_STOCK}?${q}`;
}
/** 결과 코드 분류: 20 접근 거부, 30 미등록 키, 31 기한 만료, 32 미등록 IP → 인증 / 22 호출 한도 /
 *  12 없는 서비스·폐기(서비스 주소·상세기능 경로 오류) → detail 'no_service:12' / 그 밖(10 잘못된 요청 등) → detail 코드 */
function datagokrError(code: string, rc: string): Rejected {
  if (['20', '30', '31', '32'].includes(rc)) return { key: code, reason: 'auth', detail: rc };
  if (rc === '22') return { key: code, reason: 'quota', detail: rc };
  if (rc === '12') return { key: code, reason: 'bad_response', detail: 'no_service:12' };
  return { key: code, reason: 'bad_response', detail: rc };
}
/** 주말 날짜(거래일 아님) — 국내·미국 종가에는 있을 수 없다 */
export const isWeekend = (date: string) => [0, 6].includes(new Date(`${date}T00:00:00Z`).getUTCDay());
/** 정확히 같은 단축코드만 쓴다(likeSrtnCd 는 부분 일치). [now] 가 있으면 오늘(KST) 날짜는 장 마감(15:30) 전이면 저장하지 않는다 */
export function parseDatagokr(text: string, code: string, now?: Date): Parsed<PriceQuote> {
  const out: Parsed<PriceQuote> = { quotes: [], rejected: [] };
  const j = json(text) as any;
  if (!j) {
    // 인증·경로 오류 등은 JSON 대신 XML(OpenAPI_ServiceResponse, returnReasonCode)로 오는 경우가 있다
    const rc = /<returnReasonCode>\s*(\d+)\s*<\/returnReasonCode>/.exec(text)?.[1];
    if (rc) return { ...out, rejected: [datagokrError(code, rc)] };
    const reason = /SERVICE_KEY|SERVICE KEY|registered/i.test(text) ? 'auth' : /LIMITED_NUMBER|EXCEEDS/i.test(text) ? 'quota' : 'bad_response';
    return { ...out, rejected: [{ key: code, reason }] };
  }
  const header = j?.response?.header;
  if (header?.resultCode !== '00') {
    const rc = String(header?.resultCode ?? '');
    if (rc === '03') return { ...out, empty: true }; // NODATA(휴장일·제공 전) — 오류 아님
    return { ...out, rejected: [datagokrError(code, rc)] };
  }
  const raw = j.response.body?.items?.item;
  const items: any[] = Array.isArray(raw) ? raw : raw ? [raw] : [];
  const mine = items.filter((it) => String(it?.srtnCd ?? '').replace(/^A/, '') === code);
  const total = Number(j.response.body?.totalCount);
  if (Number.isFinite(total) && total > items.length) out.rejected.push({ key: code, reason: 'missing', detail: 'truncated' });
  if (mine.length === 0) return { ...out, empty: out.rejected.length === 0 };
  for (const it of mine) {
    const date = dateText(String(it.basDt ?? ''));
    const close = decimalText(String(it.clpr ?? ''), 4);
    if (!date || !close) {
      out.rejected.push({ key: `${code}@${it.basDt}`, reason: 'bad_value' });
      continue;
    }
    if (isWeekend(date)) {
      out.rejected.push({ key: `${code}@${date}`, reason: 'bad_value', detail: 'weekend' });
      continue;
    }
    // 그날(KST) 장 마감 15:30 전이면 진행 중. 그날이 아직 오지 않은 날짜(미래)는 여기서 거르지 않고 검증 단계의 future_date 로 보고한다
    const kstStart = Date.parse(`${date}T00:00:00Z`) - 9 * 3600_000;
    if (now && now.getTime() >= kstStart && now.getTime() < Date.parse(`${date}T06:30:00Z`)) {
      out.rejected.push({ key: `${code}@${date}`, reason: 'incomplete' });
      continue;
    }
    // 장 마감(15:30 KST) 종가
    out.quotes.push({ kind: 'price', instrumentId: `KRX:${code}`, date, close, currency: 'KRW', sourceId: 'datagokr', asOf: `${date}T06:30:00Z` });
  }
  return out;
}

// ───────────── Tiingo 미국 주식·ETF 일별 종가(무료 키, 시간당 50·하루 1,000회, 개인 용도) ─────────────
// 키는 주소가 아니라 Authorization 헤더로 보낸다(주소가 로그에 남아도 키가 새지 않게). 종가는 수정 전(raw) close 를 쓴다
// (원가·직접 입력 가격과 같은 기준). 기호는 공급자 형식(BRK-B)으로 instrument.source_symbol 에 둔다.
export const TIINGO = 'https://api.tiingo.com/tiingo/daily';
export function tiingoRequest(symbol: string, from: string, apiKey: string): { url: string; headers: Record<string, string> } {
  return {
    url: `${TIINGO}/${encodeURIComponent(symbol.toLowerCase())}/prices?startDate=${from}`,
    headers: { Authorization: `Token ${apiKey}`, 'Content-Type': 'application/json' },
  };
}
export function parseTiingo(text: string, instrumentId: string, now: Date): Parsed<PriceQuote> {
  const j = json(text);
  const out: Parsed<PriceQuote> = { quotes: [], rejected: [] };
  if (!Array.isArray(j)) {
    const detail = (j as any)?.detail;
    const reason = typeof detail === 'string' && /not found/i.test(detail) ? 'not_found' : 'bad_response';
    return { ...out, rejected: [{ key: instrumentId, reason }] };
  }
  if (j.length === 0) return { ...out, empty: true };
  for (const r of j as any[]) {
    const date = dateText(r?.date);
    const close = decimalText(r?.close, 6);
    if (!date || !close) {
      out.rejected.push({ key: `${instrumentId}@${r?.date}`, reason: 'bad_value' });
      continue;
    }
    if (isWeekend(date)) {
      out.rejected.push({ key: `${instrumentId}@${date}`, reason: 'bad_value', detail: 'weekend' });
      continue;
    }
    // 날짜는 거래소 현지(뉴욕) 거래일. 장 마감 16:00 ET, Tiingo 일별 종가 준비 17:30 ET(서머타임 반영). 그 전이면 저장하지 않는다
    // 미래(뉴욕 그날이 아직 시작 전) 날짜는 검증 단계의 future_date 로 보고한다
    if (now.getTime() >= nyTime(date, 0, 0) && now.getTime() < nyTime(date, 17, 30)) {
      out.rejected.push({ key: `${instrumentId}@${date}`, reason: 'incomplete' });
      continue;
    }
    out.quotes.push({ kind: 'price', instrumentId, date, close, currency: 'USD', sourceId: 'tiingo', asOf: new Date(nyTime(date, 16, 0)).toISOString() });
  }
  return out;
}

/** 뉴욕 현지 시각(그날 hh:mm) → UTC 밀리초. 미국 서머타임: 3월 둘째 일요일 ~ 11월 첫째 일요일(UTC-4), 그 밖 UTC-5 */
export function nyTime(date: string, hh: number, mm: number): number {
  const y = Number(date.slice(0, 4));
  const nthSunday = (month: number, n: number) => {
    const first = new Date(Date.UTC(y, month, 1)).getUTCDay();
    return 1 + ((7 - first) % 7) + 7 * (n - 1);
  };
  const t = Date.parse(`${date}T00:00:00Z`);
  const start = Date.UTC(y, 2, nthSunday(2, 2));
  const end = Date.UTC(y, 10, nthSunday(10, 1));
  const offset = t >= start && t < end ? 4 : 5;
  return t + (hh + offset) * 3600_000 + mm * 60_000;
}
