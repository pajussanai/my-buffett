// Phase 7-3 수집 모듈: 모의 응답으로 해석·검증·재시도·저장 SQL 확인(네트워크·DB 사용 없음).
// 모의 응답 형식은 2026-12-01 Frankfurter·Upbit 실제 응답(키 없는 공개 읽기)과 공급자 문서를 따른다.
import { describe, expect, it } from 'vitest';
import { fetchWithRetry } from '../src/ingest/backoff';
import { dateText, decimalText, divideText } from '../src/ingest/normalize';
import {
  datagokrUrl, frankfurterUrl, koreaeximUrl, parseDatagokr, parseFrankfurter, parseKoreaexim, parseTiingo, parseUpbitDays, tiingoRequest,
} from '../src/ingest/providers';
import { errorSummary, INGEST_SQL, priceRows, runStatus } from '../src/ingest/store';
import { checkQuotes, freshness, type InstrumentInfo } from '../src/ingest/validate';

const now = new Date('2026-12-01T08:20:00Z'); // KST 17:20
const instruments = new Map<string, InstrumentInfo>([
  ['UPBIT:KRW-BTC', { id: 'UPBIT:KRW-BTC', currency: 'KRW', kind: 'crypto' }],
  ['KRX:005930', { id: 'KRX:005930', currency: 'KRW', kind: 'stock' }],
  ['US:AAPL', { id: 'US:AAPL', currency: 'USD', kind: 'stock' }],
]);

describe('정규화', () => {
  it('숫자: 지수·0·음수·NaN 거부, 쉼표 제거, 소수 자릿수 제한', () => {
    expect(decimalText(81271000.0)).toBe('81271000');
    expect(decimalText('1,385.50')).toBe('1385.5');
    expect(decimalText(0.00012345, 8)).toBe('0.00012345');
    for (const bad of [0, -1, Number.NaN, '1e5', '', null, '0.000', 'abc', 1e16]) expect(decimalText(bad), String(bad)).toBeNull();
    expect(dateText('20261128')).toBe('2026-11-28');
    expect(dateText('2026-02-30')).toBeNull();
  });
  it('환율 단위 환산: JPY(100) 905.12 → 1엔 9.0512', () => {
    expect(divideText('905.12', 100)).toBe('9.0512');
  });
});

describe('공급자 응답 해석', () => {
  it('Frankfurter 정상: 응답의 date 를 쓴다(주말 요청 → 직전 영업일), 기간 응답', () => {
    const one = parseFrankfurter('{"amount":1.0,"base":"USD","date":"2026-11-27","rates":{"KRW":1334.9}}', 'USD');
    expect(one.quotes).toEqual([{ kind: 'fx', base: 'USD', date: '2026-11-27', rate: '1334.9', sourceId: 'frankfurter', asOf: '2026-11-27T15:00:00Z' }]);
    const range = parseFrankfurter(
      '{"amount":1.0,"base":"USD","start_date":"2026-11-24","end_date":"2026-11-30","rates":{"2026-11-24":{"KRW":1344.51},"2026-11-30":{"KRW":1330.89}}}',
      'USD',
    );
    expect(range.quotes.map((q) => [q.date, q.rate])).toEqual([['2026-11-24', '1344.51'], ['2026-11-30', '1330.89']]);
    expect(frankfurterUrl('USD')).toBe('https://api.frankfurter.dev/v1/latest?base=USD&symbols=KRW');
  });

  it('Frankfurter 잘못된 응답·누락: 다른 base, KRW 없음, 0, HTML → 거부(0 으로 저장하지 않음)', () => {
    expect(parseFrankfurter('{"amount":1,"base":"EUR","date":"2026-11-27","rates":{"KRW":1}}', 'USD').rejected[0]!.reason).toBe('bad_response');
    expect(parseFrankfurter('{"amount":1,"base":"USD","date":"2026-11-27","rates":{}}', 'USD').rejected[0]!.reason).toBe('bad_value');
    expect(parseFrankfurter('{"amount":1,"base":"USD","date":"2026-11-27","rates":{"KRW":0}}', 'USD').quotes).toEqual([]);
    expect(parseFrankfurter('<html>busy</html>', 'USD').rejected[0]!.reason).toBe('bad_response');
  });

  it('수출입은행: JPY(100) 환산, 휴일 빈 배열 = 자료 없음, 인증 오류·한도 초과 구분, 주소에 키(로그 금지)', () => {
    const body = JSON.stringify([
      { result: 1, cur_unit: 'USD', deal_bas_r: '1,385.5' },
      { result: 1, cur_unit: 'JPY(100)', deal_bas_r: '905.12' },
    ]);
    const p = parseKoreaexim(body, '2026-11-28', ['USD', 'JPY', 'EUR']);
    expect(p.quotes.map((q) => [q.base, q.rate])).toEqual([['USD', '1385.5'], ['JPY', '9.0512']]);
    expect(p.rejected).toEqual([{ key: 'EUR', reason: 'missing' }]);
    expect(parseKoreaexim('[]', '2026-11-29', ['USD'])).toMatchObject({ quotes: [], empty: true });
    expect(parseKoreaexim('[{"result":3}]', '2026-11-28', ['USD']).rejected[0]!.reason).toBe('auth');
    expect(parseKoreaexim('[{"result":4}]', '2026-11-28', ['USD']).rejected[0]!.reason).toBe('quota');
    expect(koreaeximUrl('K', '2026-11-28')).toContain('oapi.koreaexim.go.kr');
  });

  it('Upbit: 끝난 봉만 저장(오늘 봉은 incomplete), KRW 마켓만, 없는 마켓 응답 거부', () => {
    const body = JSON.stringify([
      { market: 'KRW-BTC', candle_date_time_kst: '2026-12-01T09:00:00', trade_price: 81271000.0 },
      { market: 'KRW-BTC', candle_date_time_kst: '2026-11-30T09:00:00', trade_price: 80235000.0 },
    ]);
    const p = parseUpbitDays(body, 'KRW-BTC', now);
    expect(p.quotes).toEqual([
      { kind: 'price', instrumentId: 'UPBIT:KRW-BTC', date: '2026-11-30', close: '80235000', currency: 'KRW', sourceId: 'upbit', asOf: '2026-12-01T00:00:00.000Z' },
    ]);
    expect(p.rejected).toEqual([{ key: 'KRW-BTC@2026-12-01', reason: 'incomplete' }]);
    expect(parseUpbitDays(body, 'BTC-ETH', now).rejected[0]!.reason).toBe('currency_mismatch');
    expect(parseUpbitDays('{"error":{"name":404,"message":"Code not found"}}', 'KRW-NOPE', now).rejected[0]!.reason).toBe('bad_response');
  });

  it('공공데이터포털 주식: 정확히 같은 코드만(부분 일치 결과 제외), 인증 오류 XML·한도 초과 구분', () => {
    const body = JSON.stringify({
      response: {
        header: { resultCode: '00', resultMsg: 'NORMAL SERVICE.' },
        body: { items: { item: [
          { basDt: '20261127', srtnCd: '005930', itmsNm: '삼성전자', clpr: '75000' },
          { basDt: '20261127', srtnCd: '0059301', itmsNm: '다른 종목', clpr: '1000' },
        ] } },
      },
    });
    const p = parseDatagokr(body, '005930');
    expect(p.quotes.map((q) => [q.instrumentId, q.date, q.close])).toEqual([['KRX:005930', '2026-11-27', '75000']]);
    expect(parseDatagokr('<OpenAPI_ServiceResponse><returnAuthMsg>SERVICE_KEY_IS_NOT_REGISTERED_ERROR</returnAuthMsg></OpenAPI_ServiceResponse>', '005930').rejected[0]!.reason).toBe('auth');
    expect(parseDatagokr(JSON.stringify({ response: { header: { resultCode: '22' } } }), '005930').rejected[0]!.reason).toBe('quota');
    expect(datagokrUrl('K', '005930', '2026-11-20', '2026-11-28')).toContain('likeSrtnCd=005930');
  });

  it('Tiingo: 키는 헤더(주소에 없음), 장 마감 전 값은 저장 안 함, 없는 종목', () => {
    const req = tiingoRequest('BRK-B', '2026-11-20', 'secret-key');
    expect(req.url).not.toContain('secret-key');
    expect(req.headers.Authorization).toBe('Token secret-key');
    const body = JSON.stringify([
      { date: '2026-11-27T00:00:00.000Z', close: 234.5, adjClose: 234.1 }, // 금요일(거래일)
      { date: '2026-12-01T00:00:00.000Z', close: 236.0 },
    ]);
    const p = parseTiingo(body, 'US:AAPL', now);
    expect(p.quotes.map((q) => [q.date, q.close, q.currency])).toEqual([['2026-11-27', '234.5', 'USD']]);
    expect(p.rejected[0]!.reason).toBe('incomplete');
    expect(parseTiingo('{"detail":"Error: Ticker \'ZZZZ\' not found"}', 'US:ZZZZ', now).rejected[0]!.reason).toBe('not_found');
  });
});

describe('검증', () => {
  const q = (id: string, date: string, close: string, currency = 'KRW') =>
    ({ kind: 'price', instrumentId: id, date, close, currency, sourceId: 's', asOf: `${date}T00:00:00Z` }) as const;

  it('중복(같은 종목·날짜·출처)은 하나만, 미래 날짜·등록 안 된 종목·통화 불일치 거부', () => {
    const r = checkQuotes(
      [q('KRX:005930', '2026-11-27', '75000'), q('KRX:005930', '2026-11-27', '75000'), q('KRX:005930', '2026-12-02', '1'), q('US:AAPL', '2026-11-28', '234', 'KRW'), q('KRX:999999', '2026-11-27', '1')],
      { today: '2026-12-01', instruments },
    );
    expect(r.duplicates).toBe(1);
    expect(r.accepted).toHaveLength(1);
    expect(r.rejected.map((x) => x.reason).sort()).toEqual(['currency_mismatch', 'future_date', 'unknown_instrument']);
  });

  it('직전 값 대비 비정상 변동은 보류(주식 35%, 환율 10%) — 정상 시세처럼 저장하지 않음', () => {
    const prev = { 'KRX:005930': { date: '2026-11-26', value: '75000' }, USD: { date: '2026-11-26', value: '1330' } };
    const r = checkQuotes(
      [q('KRX:005930', '2026-11-27', '7500'), { kind: 'fx', base: 'USD', date: '2026-11-27', rate: '1335', sourceId: 'frankfurter', asOf: '' }],
      { today: '2026-12-01', instruments, previous: prev },
    );
    expect(r.rejected).toEqual([{ key: 'KRX:005930', reason: 'suspicious_jump', detail: '90.0% vs 2026-11-26' }]);
    expect(r.accepted).toHaveLength(1);
  });

  it('같은 날 저장값을 크게 바꾸는 정정도 보류(덮어쓰지 않음), 작은 정정은 통과', () => {
    const prev = { 'KRX:005930': { date: '2026-11-27', value: '75000' } };
    const big = checkQuotes([q('KRX:005930', '2026-11-27', '1')], { today: '2026-12-01', instruments, previous: prev });
    expect(big.rejected.map((x) => x.reason)).toEqual(['suspicious_jump']);
    const small = checkQuotes([q('KRX:005930', '2026-11-27', '75100')], { today: '2026-12-01', instruments, previous: prev });
    expect(small.accepted).toHaveLength(1);
  });

  it('오래된 가격: 공급자 최신 날짜가 기준보다 오래되면 stale', () => {
    expect(freshness('2026-11-27', '2026-12-01', 7)).toBe('fresh');
    expect(freshness('2026-11-01', '2026-12-01', 7)).toBe('stale');
    expect(freshness(null, '2026-12-01', 7)).toBe('none');
  });
});

describe('재시도(지수 백오프)', () => {
  const res = (status: number, headers: Record<string, string> = {}) => new Response(status === 200 ? '[]' : 'x', { status, headers });
  it('호출 제한 429 → Retry-After 따라 대기 후 성공', async () => {
    const waits: number[] = [];
    let n = 0;
    const r = await fetchWithRetry(async () => (++n === 1 ? res(429, { 'retry-after': '2' }) : res(200)), { sleep: async (ms) => void waits.push(ms) });
    expect(r.ok).toBe(true);
    expect(waits).toEqual([2000]);
  });
  it('네트워크 오류·5xx → 1·2·4초(지터) 대기, 4번 실패면 포기(아무것도 저장 안 함)', async () => {
    const waits: number[] = [];
    let n = 0;
    const r = await fetchWithRetry(async () => {
      n++;
      if (n % 2) throw new TypeError('fetch failed');
      return res(503);
    }, { sleep: async (ms) => void waits.push(ms), random: () => 1 });
    expect(r).toEqual({ ok: false, kind: 'server', status: 503, attempts: 4 });
    expect(waits).toEqual([1000, 2000, 4000]);
  });
  it('4xx(인증·없는 종목)는 다시 시도하지 않는다', async () => {
    let n = 0;
    const r = await fetchWithRetry(async () => (n++, res(404)), { sleep: async () => undefined });
    expect([r.ok, n]).toEqual([false, 1]);
  });
});

describe('저장 SQL·실행 기록', () => {
  it('공용 표만 쓴다: 직접 입력 가격(price_daily)·사용자 표는 건드리지 않음, 값이 같으면 갱신 없음', () => {
    const all = Object.values(INGEST_SQL).join('\n');
    expect(all).not.toMatch(/(?<!instrument_)price_daily/); // 사용자 직접 입력 가격 표
    for (const t of ['asset', 'txn', 'account', 'settings_history', 'monthly_plan']) expect(all).not.toMatch(new RegExp(`\\b${t}\\b`));
    expect(INGEST_SQL.upsertPrices).toContain('where instrument_price_daily.close is distinct from excluded.close');
    expect(INGEST_SQL.upsertFx).toContain('where fx_daily.rate is distinct from excluded.rate');
    expect(JSON.parse(priceRows([{ kind: 'price', instrumentId: 'KRX:005930', date: '2026-11-27', close: '75000', currency: 'KRW', sourceId: 'datagokr', asOf: 'x' }]))).toEqual([
      { instrument_id: 'KRX:005930', price_date: '2026-11-27', close: '75000', currency: 'KRW', source_id: 'datagokr', as_of: 'x' },
    ]);
  });
  it('상태: 전부 실패 failed, 일부 partial / 오류 요약에 키·주소 없음', () => {
    expect([runStatus(0, 2), runStatus(3, 1), runStatus(3, 0), runStatus(0, 0)]).toEqual(['failed', 'partial', 'ok', 'ok']);
    const s = errorSummary([{ key: 'USD', reason: 'auth' }, { key: 'KRX:005930', reason: 'quota' }])!;
    expect(s).toBe('auth: USD; quota: KRX:005930');
  });
});
