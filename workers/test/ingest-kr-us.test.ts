// Phase 7-3.4 국내(공공데이터포털)·미국(Tiingo) 어댑터 — 모의 응답만(실제 호출·키·DB 없음)
import { describe, expect, it } from 'vitest';
import type { Db, Rows, Statement } from '../src/db';
import {
  DATAGOKR_ETF, DATAGOKR_ETF_OPERATION, DATAGOKR_ETF_SERVICE, DATAGOKR_STOCK, DATAGOKR_STOCK_OPERATION, DATAGOKR_STOCK_SERVICE,
  datagokrUrl, joinOperation, normalizeServiceKey, nyTime, parseDatagokr, parseTiingo, tiingoRequest,
} from '../src/ingest/providers';
import { defaultSourceSymbol, validateInstrument } from '../src/ingest/registry';
import { runJob, type RunDeps } from '../src/ingest/run';

const item = (basDt: string, clpr: string, srtnCd = '005930') => ({ basDt, srtnCd, isinCd: 'KR7005930003', itmsNm: '삼성전자', clpr });
const body = (items: unknown[], extra: Record<string, unknown> = {}) =>
  JSON.stringify({ response: { header: { resultCode: '00', resultMsg: 'NORMAL SERVICE.' }, body: { items: { item: items }, totalCount: items.length, ...extra } } });
const AFTER_CLOSE = new Date('2026-12-01T07:00:00Z'); // KST 12-01 16:00

describe('공공데이터포털(국내 주식·ETF)', () => {
  it('정상: 정확히 같은 코드만, 날짜·종가·KRW, 기준 시각 15:30 KST', () => {
    const p = parseDatagokr(body([item('20261127', '75,000'), item('20261127', '1000', '0059301')]), '005930', AFTER_CLOSE);
    expect(p.quotes).toEqual([{ kind: 'price', instrumentId: 'KRX:005930', date: '2026-11-27', close: '75000', currency: 'KRW', sourceId: 'datagokr', asOf: '2026-11-27T06:30:00Z' }]);
  });

  it('빈 응답: NODATA(03)·항목 없음·다른 종목만 → 자료 없음(오류 아님)', () => {
    expect(parseDatagokr(JSON.stringify({ response: { header: { resultCode: '03', resultMsg: 'NODATA_ERROR' } } }), '005930')).toMatchObject({ quotes: [], rejected: [], empty: true });
    expect(parseDatagokr(body([]), '005930')).toMatchObject({ empty: true });
    expect(parseDatagokr(body([item('20261127', '1', '005935')]), '005930')).toMatchObject({ quotes: [], empty: true }); // 잘못된 기호(부분 일치)는 쓰지 않음
  });

  it('오류 코드: 인증(20·30·31·32, XML 응답)·한도(22)·잘못된 요청(10)', () => {
    for (const [rc, reason] of [['20', 'auth'], ['30', 'auth'], ['31', 'auth'], ['32', 'auth'], ['22', 'quota'], ['10', 'bad_response']] as const) {
      expect(parseDatagokr(JSON.stringify({ response: { header: { resultCode: rc } } }), '005930').rejected[0]!.reason, rc).toBe(reason);
    }
    expect(parseDatagokr('<OpenAPI_ServiceResponse><cmmMsgHeader><returnAuthMsg>SERVICE_KEY_IS_NOT_REGISTERED_ERROR</returnAuthMsg></cmmMsgHeader></OpenAPI_ServiceResponse>', '005930').rejected[0]!.reason).toBe('auth');
  });

  it('XML 오류 응답: returnReasonCode 로 분류(12 서비스 경로 오류, 30 인증, 22 한도)', () => {
    const xml = (rc: string, msg: string) =>
      `<OpenAPI_ServiceResponse><cmmMsgHeader><errMsg>SERVICE ERROR</errMsg><returnAuthMsg>${msg}</returnAuthMsg><returnReasonCode>${rc}</returnReasonCode></cmmMsgHeader></OpenAPI_ServiceResponse>`;
    expect(parseDatagokr(xml('12', 'NO_OPENAPI_SERVICE_ERROR'), '005930').rejected).toEqual([{ key: '005930', reason: 'bad_response', detail: 'no_service:12' }]);
    expect(parseDatagokr(xml('30', 'SERVICE_KEY_IS_NOT_REGISTERED_ERROR'), '005930').rejected).toEqual([{ key: '005930', reason: 'auth', detail: '30' }]);
    expect(parseDatagokr(xml('22', 'LIMITED_NUMBER_OF_SERVICE_REQUESTS_EXCEEDS_ERROR'), '005930').rejected).toEqual([{ key: '005930', reason: 'quota', detail: '22' }]);
    expect(parseDatagokr(JSON.stringify({ response: { header: { resultCode: '12' } } }), '005930').rejected[0]!.detail).toBe('no_service:12');
  });

  it('ETF 정상 응답(증권상품 필드 포함)·빈 응답', () => {
    const etf = { basDt: '20261127', srtnCd: '069500', isinCd: 'KR7069500007', itmsNm: 'KODEX 200', clpr: '35,120', nav: '35100.5', bssIdxIdxNm: '코스피 200' };
    expect(parseDatagokr(body([etf]), '069500', AFTER_CLOSE).quotes).toEqual([{ kind: 'price', instrumentId: 'KRX:069500', date: '2026-11-27', close: '35120', currency: 'KRW', sourceId: 'datagokr', asOf: '2026-11-27T06:30:00Z' }]);
    expect(parseDatagokr(body([]), '069500')).toMatchObject({ quotes: [], rejected: [], empty: true });
  });

  it('거래일·지연: 주말 날짜 거부, 오늘(KST) 날짜는 15:30 전이면 진행 중, 미래 날짜는 검증 단계로(여기서 incomplete 아님)', () => {
    expect(parseDatagokr(body([item('20261128', '75000')]), '005930', AFTER_CLOSE).rejected).toEqual([{ key: '005930@2026-11-28', reason: 'bad_value', detail: 'weekend' }]);
    const before = new Date('2026-12-01T05:00:00Z'); // KST 14:00
    expect(parseDatagokr(body([item('20261201', '76000')]), '005930', before).rejected[0]!.reason).toBe('incomplete');
    expect(parseDatagokr(body([item('20261201', '76000')]), '005930', AFTER_CLOSE).quotes).toHaveLength(1);
    expect(parseDatagokr(body([item('20261204', '76000')]), '005930', AFTER_CLOSE).quotes.map((q) => q.date)).toEqual(['2026-12-04']); // 미래 → 검증에서 future_date
  });

  it('잘림 감지(totalCount > 받은 행), 0·음수·문자 가격 거부', () => {
    const p = parseDatagokr(body([item('20261127', '75000')], { totalCount: 250 }), '005930', AFTER_CLOSE);
    expect(p.rejected).toEqual([{ key: '005930', reason: 'missing', detail: 'truncated' }]);
    for (const bad of ['0', '-1', 'abc', '']) expect(parseDatagokr(body([item('20261127', bad)]), '005930', AFTER_CLOSE).quotes, bad).toEqual([]);
  });

  it('주소(7-3.4c): 주식·ETF 정확한 호출 주소, 상세기능·_V2 중복 없음', () => {
    const stock = new URL(datagokrUrl('K', '005930', '2026-11-20', '2026-12-01'));
    const etf = new URL(datagokrUrl('K', '069500', '2026-11-20', '2026-12-01', 'etf'));
    expect(stock.origin + stock.pathname).toBe('https://apis.data.go.kr/1160100/GetStockSecuritiesInfoService_V2/getStockPriceInfo_V2');
    expect(etf.origin + etf.pathname).toBe('https://apis.data.go.kr/1160100/GetSecuritiesProductInfoService_V2/getETFPriceInfo_V2');
    expect(DATAGOKR_STOCK).toBe('https://apis.data.go.kr/1160100/GetStockSecuritiesInfoService_V2/getStockPriceInfo_V2');
    expect(DATAGOKR_ETF).toBe('https://apis.data.go.kr/1160100/GetSecuritiesProductInfoService_V2/getETFPriceInfo_V2');
    for (const u of [stock, etf]) {
      expect(u.pathname.match(/_V2/g)).toHaveLength(2); // 서비스 1 + 상세기능 1
      expect(u.pathname).not.toMatch(/_V2_V2|\/\/|PriceInfo_V2\/get/);
      expect(u.pathname.split('/').filter(Boolean)).toHaveLength(3); // 1160100 / 서비스 / 상세기능
    }
    // 'stock' 이외 종류(지정 없음 포함)는 주식 경로
    expect(new URL(datagokrUrl('K', '005930', '2026-11-20', '2026-12-01', 'stock')).pathname).toBe(stock.pathname);
  });

  it('주소 잇기: 앞뒤 / 정리, 이미 붙은 상세기능은 다시 붙이지 않음', () => {
    const want = 'https://apis.data.go.kr/1160100/GetStockSecuritiesInfoService_V2/getStockPriceInfo_V2';
    expect(joinOperation(DATAGOKR_STOCK_SERVICE, DATAGOKR_STOCK_OPERATION)).toBe(want);
    expect(joinOperation(DATAGOKR_STOCK_SERVICE + '/', '/' + DATAGOKR_STOCK_OPERATION)).toBe(want);
    expect(joinOperation(want, DATAGOKR_STOCK_OPERATION)).toBe(want);
    expect(joinOperation(DATAGOKR_ETF_SERVICE, DATAGOKR_ETF_OPERATION)).toBe('https://apis.data.go.kr/1160100/GetSecuritiesProductInfoService_V2/getETFPriceInfo_V2');
  });

  it('요청 파라미터: 공식 이름만, 기간 [from, to] (endBasDt 는 "작은"=제외 → to 다음 날), json', () => {
    for (const kind of ['stock', 'etf']) {
      const u = new URL(datagokrUrl('K', '069500', '2026-11-20', '2026-12-01', kind));
      expect([...u.searchParams.keys()].sort()).toEqual(['beginBasDt', 'endBasDt', 'likeSrtnCd', 'numOfRows', 'pageNo', 'resultType', 'serviceKey']);
      expect(Object.fromEntries([...u.searchParams].filter(([k]) => k !== 'serviceKey'))).toEqual({
        resultType: 'json', likeSrtnCd: '069500', beginBasDt: '20261120', endBasDt: '20261202', numOfRows: '30', pageNo: '1',
      });
    }
    // 월말·연말 넘김
    expect(new URL(datagokrUrl('K', '005930', '2026-12-01', '2026-12-31')).searchParams.get('endBasDt')).toBe('20270101');
    expect(new URL(datagokrUrl('K', '005930', '2026-02-01', '2026-02-28')).searchParams.get('endBasDt')).toBe('20260301');
  });

  it('주소: 1년 백필은 한 번에(행 수), Encoding 키를 넣어도 한 번만 인코딩', () => {
    expect(new URL(datagokrUrl('K', '005930', '2025-12-01', '2026-12-01')).searchParams.get('numOfRows')).toBe('371');
    expect(new URL(datagokrUrl('K', '005930', '2026-11-22', '2026-12-01')).searchParams.get('numOfRows')).toBe('30');
    const raw = 'ab+c/d==';
    expect(normalizeServiceKey('ab%2Bc%2Fd%3D%3D')).toBe(raw);
    const a = datagokrUrl(raw, '005930', '2026-11-20', '2026-12-01');
    const b = datagokrUrl('ab%2Bc%2Fd%3D%3D', '005930', '2026-11-20', '2026-12-01');
    expect(a).toBe(b);
    expect(new URL(a).searchParams.get('serviceKey')).toBe(raw);
  });
});

describe('Tiingo(미국 주식·ETF)', () => {
  it('뉴욕 시간대·서머타임: 2026-03-08~11-01 은 UTC-4, 그 밖은 UTC-5', () => {
    expect(new Date(nyTime('2026-03-06', 16, 0)).toISOString()).toBe('2026-03-06T21:00:00.000Z');
    expect(new Date(nyTime('2026-03-09', 16, 0)).toISOString()).toBe('2026-03-09T20:00:00.000Z');
    expect(new Date(nyTime('2026-10-30', 16, 0)).toISOString()).toBe('2026-10-30T20:00:00.000Z');
    expect(new Date(nyTime('2026-11-02', 16, 0)).toISOString()).toBe('2026-11-02T21:00:00.000Z');
  });

  it('완료 판정: 그날 17:30 ET(일별 종가 준비) 전이면 진행 중, 기준 시각은 장 마감 16:00 ET', () => {
    const summer = JSON.stringify([{ date: '2026-07-01T00:00:00.000Z', close: 470.25 }]);
    expect(parseTiingo(summer, 'NYSE:BRK.B', new Date('2026-07-01T21:29:00Z')).rejected[0]!.reason).toBe('incomplete');
    expect(parseTiingo(summer, 'NYSE:BRK.B', new Date('2026-07-01T21:30:00Z')).quotes[0]).toMatchObject({ date: '2026-07-01', close: '470.25', currency: 'USD', asOf: '2026-07-01T20:00:00.000Z' });
    const winter = JSON.stringify([{ date: '2026-12-01T00:00:00.000Z', close: 480 }]);
    expect(parseTiingo(winter, 'NYSE:BRK.B', new Date('2026-12-01T22:00:00Z')).rejected[0]!.reason).toBe('incomplete'); // 예전 기준(21:00Z)이면 저장됐을 값
    expect(parseTiingo(winter, 'NYSE:BRK.B', new Date('2026-12-01T22:30:00Z')).quotes[0]!.asOf).toBe('2026-12-01T21:00:00.000Z');
  });

  it('빈 응답·없는 종목·주말·0 이하 가격·미래 날짜(검증 단계로)', () => {
    const now = new Date('2026-12-02T00:00:00Z');
    expect(parseTiingo('[]', 'NYSE:BRK.B', now)).toMatchObject({ quotes: [], empty: true });
    expect(parseTiingo('{"detail":"Error: Ticker \'ZZZZ\' not found"}', 'NYSE:ZZZZ', now).rejected[0]!.reason).toBe('not_found');
    expect(parseTiingo(JSON.stringify([{ date: '2026-11-28T00:00:00.000Z', close: 1 }]), 'NYSE:BRK.B', now).rejected[0]!.detail).toBe('weekend');
    expect(parseTiingo(JSON.stringify([{ date: '2026-11-27T00:00:00.000Z', close: 0 }]), 'NYSE:BRK.B', now).rejected[0]!.reason).toBe('bad_value');
    expect(parseTiingo(JSON.stringify([{ date: '2026-12-04T00:00:00.000Z', close: 1 }]), 'NYSE:BRK.B', now).quotes).toHaveLength(1); // 미래 → 검증에서 future_date
  });

  it('기호: 공식 BRK.B → Tiingo BRK-B(주소는 소문자), 키는 헤더만', () => {
    expect(defaultSourceSymbol('tiingo', 'BRK.B')).toBe('BRK-B');
    const r = tiingoRequest('BRK-B', '2026-11-20', 'secret');
    expect(r.url).toBe('https://api.tiingo.com/tiingo/daily/brk-b/prices?startDate=2026-11-20');
    expect(r.headers.Authorization).toBe('Token secret');
  });
});

// ───────────── 작업 단위(모의 DB) ─────────────
class ScriptDb implements Db {
  calls: Statement[][] = [];
  constructor(private respond: (s: Statement) => Rows) {}
  async transaction(st: Statement[]) {
    this.calls.push(st);
    return st.map((s) => this.respond(s));
  }
  find(f: string) {
    return this.calls.flat().find((s) => s.text.includes(f));
  }
}
function db(instruments: Rows, previous: Rows = []) {
  return new ScriptDb((s) =>
    s.text.startsWith('insert into ingest_log') ? [{ id: 1 }]
    : s.text.startsWith('select id, currency') ? instruments
    : s.text.includes('from instrument_price_daily where instrument_id = any') ? previous
    : [],
  );
}
const NOW = new Date('2026-12-02T05:00:00Z'); // KST 12-02(수) 14:00, 뉴욕 12-02 00:00
function deps(d: Db, fetchImpl: RunDeps['fetch'], keys: RunDeps['keys'] = { datagokr: 'K1', tiingo: 'K2' }): RunDeps {
  // 저장값이 없는 대상도 호출하는 경로(PC 초기 백필 모드). 일별(Worker) 모드는 ingest-daily.test.ts
  return { db: d, fetch: fetchImpl, now: () => NOW, keys, fxCurrencies: [], sleep: async () => undefined, mode: 'backfill' };
}

describe('작업: 국내·미국', () => {
  it('국내 ETF 는 증권상품 경로로, 주식은 주식 경로로, 각각 저장', async () => {
    const d = db([
      { id: 'KRX:005930', currency: 'KRW', kind: 'stock', source_id: 'datagokr', source_symbol: '005930' },
      { id: 'KRX:069500', currency: 'KRW', kind: 'etf', source_id: 'datagokr', source_symbol: '069500' },
    ]);
    const urls: string[] = [];
    const r = await runJob('kr', deps(d, async (url) => {
      urls.push(url);
      const code = /likeSrtnCd=(\d+)/.exec(url)![1]!;
      return new Response(body([item('20261201', code === '005930' ? '76000' : '35000', code)]));
    }));
    expect(r.status).toBe('ok');
    expect(urls.map((u) => new URL(u).pathname)).toEqual([
      '/1160100/GetStockSecuritiesInfoService_V2/getStockPriceInfo_V2',
      '/1160100/GetSecuritiesProductInfoService_V2/getETFPriceInfo_V2',
    ]);
    expect(urls.every((u) => !u.includes('K1') || u.includes('serviceKey=K1'))).toBe(true);
    expect(JSON.parse(d.find('insert into instrument_price_daily')!.params[0] as string).map((x: any) => [x.instrument_id, x.close])).toEqual([['KRX:005930', '76000'], ['KRX:069500', '35000']]);
  });

  it('주식·ETF 경로 독립: 주식 경로 오류(HTTP 400·코드 12)·ETF 인증 오류(HTTP 401·코드 30)는 각자 실패, 나머지는 저장', async () => {
    const xml = (rc: string, msg: string) => `<OpenAPI_ServiceResponse><cmmMsgHeader><returnAuthMsg>${msg}</returnAuthMsg><returnReasonCode>${rc}</returnReasonCode></cmmMsgHeader></OpenAPI_ServiceResponse>`;
    const ins = [
      { id: 'KRX:005930', currency: 'KRW', kind: 'stock', source_id: 'datagokr', source_symbol: '005930' },
      { id: 'KRX:069500', currency: 'KRW', kind: 'etf', source_id: 'datagokr', source_symbol: '069500' },
    ];
    // 1) 주식 경로만 오류 → ETF 저장, 상태 partial, 오류는 서비스 경로로 분류
    const d1 = db(ins);
    const r1 = await runJob('kr', deps(d1, async (url) =>
      url.includes('/getStockPriceInfo_V2?')
        ? new Response(xml('12', 'NO_OPENAPI_SERVICE_ERROR'), { status: 400 })
        : new Response(body([item('20261201', '35000', '069500')]))));
    expect(r1.status).toBe('partial');
    expect(r1.rejected).toEqual([{ key: 'KRX:005930', reason: 'bad_response', detail: 'no_service:12' }]);
    expect(JSON.parse(d1.find('insert into instrument_price_daily')!.params[0] as string).map((x: any) => x.instrument_id)).toEqual(['KRX:069500']);
    // 2) ETF 만 인증 오류 → 주식 저장, 오류는 인증으로 분류
    const d2 = db(ins);
    const r2 = await runJob('kr', deps(d2, async (url) =>
      url.includes('/getETFPriceInfo_V2?')
        ? new Response(xml('30', 'SERVICE_KEY_IS_NOT_REGISTERED_ERROR'), { status: 401 })
        : new Response(body([item('20261201', '76000', '005930')]))));
    expect(r2.status).toBe('partial');
    expect(r2.rejected).toEqual([{ key: 'KRX:069500', reason: 'auth', detail: '30' }]);
    // 3) 본문 없는 4xx 는 기존 분류(HTTP 상태) 유지
    const r3 = await runJob('kr', deps(db(ins), async () => new Response('', { status: 403 })));
    expect(r3.status).toBe('failed');
    expect(r3.rejected.map((x) => x.reason)).toEqual(['auth', 'auth']);
  });

  it('미국: 공식 id(NYSE:BRK.B)로 저장, Tiingo 기호로 요청 / 통화 불일치 거부 / 비정상 변동 보류', async () => {
    const d = db([{ id: 'NYSE:BRK.B', currency: 'USD', kind: 'stock', source_id: 'tiingo', source_symbol: 'BRK-B' }], [{ key: 'NYSE:BRK.B', date: '2026-11-27', value: '470' }]);
    const r = await runJob('us', deps(d, async () => new Response(JSON.stringify([{ date: '2026-12-01T00:00:00.000Z', close: 472.1 }]))));
    expect(r.status).toBe('ok');
    expect(JSON.parse(d.find('insert into instrument_price_daily')!.params[0] as string)[0]).toMatchObject({ instrument_id: 'NYSE:BRK.B', close: '472.1', currency: 'USD' });

    const wrong = db([{ id: 'NYSE:BRK.B', currency: 'KRW', kind: 'stock', source_id: 'tiingo', source_symbol: 'BRK-B' }]);
    const w = await runJob('us', deps(wrong, async () => new Response(JSON.stringify([{ date: '2026-12-01T00:00:00.000Z', close: 472.1 }]))));
    expect(w.rejected.map((x) => x.reason)).toEqual(['currency_mismatch']);
    expect(wrong.find('insert into instrument_price_daily')).toBeUndefined();

    const jump = db([{ id: 'NYSE:BRK.B', currency: 'USD', kind: 'stock', source_id: 'tiingo', source_symbol: 'BRK-B' }], [{ key: 'NYSE:BRK.B', date: '2026-11-27', value: '470' }]);
    const j = await runJob('us', deps(jump, async () => new Response(JSON.stringify([{ date: '2026-12-01T00:00:00.000Z', close: 4.7 }]))));
    expect(j.rejected.map((x) => x.reason)).toEqual(['suspicious_jump']);
    expect(jump.find('insert into instrument_price_daily')).toBeUndefined();
  });

  it('네트워크 오류(재시도 후 포기)·인증 실패(401) → 저장 없음, 다른 공급자 작업은 영향 없음', async () => {
    const krDb = db([{ id: 'KRX:005930', currency: 'KRW', kind: 'stock', source_id: 'datagokr', source_symbol: '005930' }]);
    let n = 0;
    const kr = await runJob('kr', deps(krDb, async () => {
      n++;
      throw new TypeError('fetch failed');
    }));
    expect([kr.status, n, kr.rejected[0]!.reason]).toEqual(['failed', 4, 'network']);
    expect(krDb.find('insert into instrument_price_daily')).toBeUndefined();
    const auth = await runJob('us', deps(db([{ id: 'NYSE:BRK.B', currency: 'USD', kind: 'stock', source_id: 'tiingo', source_symbol: 'BRK-B' }]), async () => new Response('{"detail":"Invalid token"}', { status: 401 })));
    expect([auth.status, auth.rejected[0]!.reason]).toEqual(['failed', 'auth']);
    // 국내가 실패해도 미국 작업은 따로(다른 Cron) 정상
    const usDb = db([{ id: 'NYSE:BRK.B', currency: 'USD', kind: 'stock', source_id: 'tiingo', source_symbol: 'BRK-B' }]);
    const us = await runJob('us', deps(usDb, async () => new Response(JSON.stringify([{ date: '2026-12-01T00:00:00.000Z', close: 472 }]))));
    expect(us.status).toBe('ok');
  });

  it('키가 없으면 그 작업만 꺼짐(DB·외부 호출 없음), 키가 필요 없는 환율·코인은 그대로', async () => {
    for (const job of ['kr', 'us'] as const) {
      const d = db([]);
      let calls = 0;
      const r = await runJob(job, deps(d, async () => (calls++, new Response('[]')), {}));
      expect([r.status, calls, d.calls.length, r.rejected[0]!.detail], job).toEqual(['skipped', 0, 0, 'missing_key']);
    }
    const fx = await runJob('fx', deps(db([]), async () => new Response('{}'), {}));
    expect(fx.status).toBe('ok'); // 대상 통화 없음 → 할 일 없음(꺼지지 않음)
  });
});

describe('종목 등록 확장', () => {
  it('국내 주식·ETF, 미국 NASDAQ·NYSE·ARCA·AMEX·BATS, 출처 기호 생략 시 공식 기호에서 만듦', () => {
    expect(validateInstrument({ exchange: 'KRX', symbol: '005930', name: '삼성전자', kind: 'stock', source_id: 'datagokr' })).toMatchObject({ id: 'KRX:005930', source_symbol: '005930', currency: 'KRW' });
    expect(validateInstrument({ exchange: 'KRX', symbol: '069500', name: 'KODEX 200', kind: 'etf', source_id: 'datagokr' })).toMatchObject({ id: 'KRX:069500', kind: 'etf' });
    expect(validateInstrument({ exchange: 'NYSE', symbol: 'BRK.B', name: 'Berkshire B', kind: 'stock', source_id: 'tiingo' })).toMatchObject({ id: 'NYSE:BRK.B', source_symbol: 'BRK-B', currency: 'USD' });
    expect(validateInstrument({ exchange: 'AMEX', symbol: 'SPY', name: 'SPDR S&P 500', kind: 'etf', source_id: 'tiingo' })).toMatchObject({ id: 'AMEX:SPY' });
    expect(validateInstrument({ exchange: 'BATS', symbol: 'IBIT', name: 'iShares Bitcoin', kind: 'etf', source_id: 'tiingo' })).toMatchObject({ id: 'BATS:IBIT' });
    expect(() => validateInstrument({ exchange: 'BATS', symbol: 'AAPL', name: 'x', kind: 'stock', source_id: 'tiingo' })).toThrow(); // BATS 는 ETF 만
    expect(() => validateInstrument({ exchange: 'NASDAQ', symbol: 'AAPL', name: 'Apple', kind: 'stock', source_id: 'tiingo', currency: 'KRW' })).toThrow();
  });
});
