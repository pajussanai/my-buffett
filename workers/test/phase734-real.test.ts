// Phase 7-3.4b 실제 공급자(공공데이터포털·Tiingo) + 실제 개발 DB.
// 실행 조건: workers/.dev.vars 에 사용자가 직접 넣은 DATAGOKR_KEY·TIINGO_KEY 와 임시 DATABASE_URL_INGEST 가 있을 때.
// 키·요청 주소(키 포함)·비밀번호·UID 는 출력하지 않는다. 출력은 응답 구조(필드 이름·결과 코드·행 수)와 공개 시세뿐.
//   P) 응답 확인(소량 호출, DB 쓰기 없음)  R) 확인된 종목만 등록(mb_ingest)  — 수집은 수집 Worker Cron 경로로 따로 실행
import { env } from 'cloudflare:test';
import { neon } from '@neondatabase/serverless';
import { describe, expect, it } from 'vitest';
import { datagokrUrl, parseDatagokr, parseTiingo, tiingoRequest } from '../src/ingest/providers';
import { REGISTRY_SQL, validateInstrument } from '../src/ingest/registry';
import { kstDate } from '../src/ingest/normalize';
import { realOn } from './real-plans';

// 명령에서 MB_REAL_TESTS=phase734-real 와 MB_REAL_CALLS 를 직접 지정했을 때만 실행(.dev.vars 의 키만으로는 실행되지 않음, test/real-plans.ts)
const ON = realOn(env.MB_REAL_TESTS, 'phase734-real');

const KEY_D = env.DATAGOKR_KEY;
const KEY_T = env.TIINGO_KEY;
const ingestUrl = env.INGEST_DB_URL;
const now = new Date();
const today = kstDate(now);
const back = (n: number) => new Date(Date.parse(today) - n * 86_400_000).toISOString().slice(0, 10);
const UA = { 'User-Agent': 'mb-collector-dev/0.1', Accept: 'application/json' };
const confirmed = new Set<string>(); // 응답으로 확인된 종목 id

function shape(o: unknown): string {
  if (Array.isArray(o)) return `[${o.length}]`;
  if (o && typeof o === 'object') return `{${Object.keys(o).join(',')}}`;
  return typeof o;
}

describe.skipIf(!ON || !KEY_D)('7-3.4b P: 공공데이터포털 실제 응답', () => {
  for (const [code, kind, name] of [['005930', 'stock', '삼성전자'], ['069500', 'etf', 'KODEX 200']] as const) {
    it(`${kind} ${code}: 경로·결과 코드·필드·종가`, async () => {
      const res = await fetch(datagokrUrl(KEY_D, code, back(10), today, kind), { headers: UA });
      const text = await res.text();
      let j: any;
      try {
        j = JSON.parse(text);
      } catch {
        j = undefined;
      }
      const header = j?.response?.header;
      const bodyObj = j?.response?.body;
      const raw = bodyObj?.items?.item;
      const items: any[] = Array.isArray(raw) ? raw : raw ? [raw] : [];
      console.log(JSON.stringify({
        api: kind, http: res.status, contentType: res.headers.get('content-type'), json: !!j,
        resultCode: header?.resultCode, resultMsg: header?.resultMsg,
        body: shape(bodyObj), totalCount: bodyObj?.totalCount, numOfRows: bodyObj?.numOfRows, pageNo: bodyObj?.pageNo,
        itemFields: items[0] ? Object.keys(items[0]) : [], rows: items.length,
        sample: items.slice(0, 2).map((x) => ({ basDt: x.basDt, srtnCd: x.srtnCd, isinCd: x.isinCd, itmsNm: x.itmsNm, clpr: x.clpr, mrktCtg: x.mrktCtg })),
        nonJsonHead: j ? undefined : text.replace(/serviceKey=[^&"<\s]+/gi, 'serviceKey=***').slice(0, 160),
      }));
      const p = parseDatagokr(text, code, now);
      console.log(JSON.stringify({ parsed: p.quotes.length, rejected: p.rejected.map((r) => `${r.reason}${r.detail ? ':' + r.detail : ''}`), latest: p.quotes.at(-1)?.date ?? p.quotes[0]?.date }));
      expect(res.status).toBe(200);
      expect(header?.resultCode).toBe('00');
      expect(p.quotes.length).toBeGreaterThan(0);
      expect(p.quotes.every((q) => q.currency === 'KRW' && Number(q.close) > 0)).toBe(true);
      confirmed.add(`KRX:${code}`);
    });
  }

  it('자료 없음(주말만 조회): 결과 코드와 처리', async () => {
    const sat = '2026-11-28';
    const res = await fetch(datagokrUrl(KEY_D, '005930', sat, sat), { headers: UA }); // endBasDt 는 제외 기준 → 토요일 하루만
    const text = await res.text();
    const j = (() => { try { return JSON.parse(text); } catch { return undefined; } })();
    const p = parseDatagokr(text, '005930', now);
    console.log(JSON.stringify({ http: res.status, resultCode: j?.response?.header?.resultCode, totalCount: j?.response?.body?.totalCount, parsedEmpty: !!p.empty, rejected: p.rejected.map((r) => r.reason) }));
    expect(p.quotes).toHaveLength(0);
    expect(p.rejected.filter((r) => r.reason !== 'missing')).toHaveLength(0);
  });
});

describe.skipIf(!ON || !KEY_T)('7-3.4b P: Tiingo 실제 응답', () => {
  for (const [sym, id] of [['AAPL', 'NASDAQ:AAPL'], ['SPY', 'ARCA:SPY']] as const) {
    it(`${id}: 경로·인증 헤더·필드·종가`, async () => {
      const r = tiingoRequest(sym, back(10), KEY_T);
      const res = await fetch(r.url, { headers: { ...UA, ...r.headers } });
      const text = await res.text();
      const j = (() => { try { return JSON.parse(text); } catch { return undefined; } })();
      console.log(JSON.stringify({
        id, http: res.status, path: new URL(r.url).pathname + new URL(r.url).search, rows: Array.isArray(j) ? j.length : shape(j),
        fields: Array.isArray(j) && j[0] ? Object.keys(j[0]) : [], sample: Array.isArray(j) ? j.slice(-2).map((x: any) => ({ date: x.date, close: x.close, adjClose: x.adjClose })) : undefined,
      }));
      const p = parseTiingo(text, id, now);
      console.log(JSON.stringify({ parsed: p.quotes.length, rejected: p.rejected.map((x) => x.reason), latest: p.quotes.at(-1)?.date }));
      expect(res.status).toBe(200);
      expect(p.quotes.length).toBeGreaterThan(0);
      expect(p.quotes.every((q) => q.currency === 'USD' && Number(q.close) > 0)).toBe(true);
      confirmed.add(id);
    });
  }

  it('존재하지 않는 종목: 응답 형식과 처리', async () => {
    const r = tiingoRequest('ZZZZZQ', back(10), KEY_T);
    const res = await fetch(r.url, { headers: { ...UA, ...r.headers } });
    const text = await res.text();
    console.log(JSON.stringify({ http: res.status, body: text.slice(0, 120) }));
    expect(res.status).not.toBe(200);
  });
});

describe.skipIf(!ON || !KEY_D || !KEY_T || !ingestUrl)('7-3.4b R: 확인된 종목만 등록(mb_ingest)', () => {
  it('국내 주식·ETF, 미국 주식·ETF 등록(이미 있으면 그대로)', async () => {
    const specs = [
      { exchange: 'KRX', symbol: '005930', name: '삼성전자', kind: 'stock', source_id: 'datagokr' },
      { exchange: 'KRX', symbol: '069500', name: 'KODEX 200', kind: 'etf', source_id: 'datagokr' },
      { exchange: 'NASDAQ', symbol: 'AAPL', name: 'Apple Inc.', kind: 'stock', source_id: 'tiingo' },
      { exchange: 'ARCA', symbol: 'SPY', name: 'SPDR S&P 500 ETF Trust', kind: 'etf', source_id: 'tiingo' },
    ];
    const sql = neon(ingestUrl);
    const done: string[] = [];
    for (const s of specs) {
      const v = validateInstrument(s);
      if (!confirmed.has(v.id)) continue; // 실제 응답으로 확인 못 한 종목은 등록하지 않는다
      const [cur] = await sql.transaction([sql.query(REGISTRY_SQL.get, [v.id])]);
      if ((cur as any[]).length === 0) {
        const [rows] = await sql.transaction([sql.query(REGISTRY_SQL.insert, [v.id, v.name, v.kind, v.currency, v.source_id, v.source_symbol, JSON.stringify(v.alt_symbols)])]);
        expect((rows as any[])[0]?.id, v.id).toBe(v.id);
      }
      done.push(v.id);
    }
    const [list] = await sql.transaction([sql.query('select id, kind, currency::text c, source_id, source_symbol, is_active from instrument order by id')]);
    console.log(JSON.stringify({ registered: done, all: (list as any[]).map((r) => `${r.id}/${r.kind}/${r.c}/${r.source_id}:${r.source_symbol}/${r.is_active}`) }));
    expect(done.sort()).toEqual(['ARCA:SPY', 'KRX:005930', 'KRX:069500', 'NASDAQ:AAPL']);
  });
});
