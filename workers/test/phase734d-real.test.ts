// Phase 7-3.4d 공공데이터포털 실제 응답 확인 — DB 연결 없음(종목 등록·시세 저장 없음).
// 실행 조건: workers/.dev.vars 에 사용자가 직접 넣은 DATAGOKR_KEY 가 있을 때. 이 파일만 따로 실행한다.
// 키·키가 든 요청 주소는 출력하지 않는다. 출력은 HTTP 상태·결과 코드·필드 이름·공개 시세 값뿐.
// 호출은 모두 6회: 주식 2(어댑터 기간·endBasDt 제외 확인) + ETF 2(같음) + 주말 1 + 없는 코드 1
import { env } from 'cloudflare:test';
import { describe, expect, it } from 'vitest';
import { DATAGOKR_ETF, DATAGOKR_STOCK, datagokrUrl, normalizeServiceKey, parseDatagokr } from '../src/ingest/providers';
import { realOn } from './real-plans';

// 명령에서 MB_REAL_TESTS=phase734d-real 와 MB_REAL_CALLS 를 직접 지정했을 때만 실행(.dev.vars 의 키만으로는 실행되지 않음, test/real-plans.ts)
const ON = realOn(env.MB_REAL_TESTS, 'phase734d-real');

const KEY = env.DATAGOKR_KEY;
const UA = { 'User-Agent': 'mb-collector-dev/0.1', Accept: 'application/json' };
// 2026-11-23(월)~11-27(금): 공휴일 없는 지난 주, 자료 제공(다음 영업일 13시 이후)이 끝난 기간
const FROM = '2026-11-23';
const TO = '2026-11-27';
const NOW = new Date();

interface Got { http: number; contentType: string | null; text: string; j: any }
async function call(url: string): Promise<Got> {
  const res = await fetch(url, { headers: UA });
  const text = await res.text();
  let j: any;
  try {
    j = JSON.parse(text);
  } catch {
    j = undefined;
  }
  return { http: res.status, contentType: res.headers.get('content-type'), text, j };
}
/** 어댑터를 거치지 않고 공식 파라미터를 그대로 보낸다(endBasDt 원래 의미 확인용) */
function rawUrl(base: string, params: Record<string, string>): string {
  return `${base}?${new URLSearchParams({ serviceKey: normalizeServiceKey(KEY!), resultType: 'json', numOfRows: '30', pageNo: '1', ...params })}`;
}
function items(g: Got): any[] {
  const raw = g.j?.response?.body?.items?.item;
  return Array.isArray(raw) ? raw : raw ? [raw] : [];
}
function summary(label: string, g: Got) {
  const it = items(g);
  const head = g.j?.response?.header;
  const body = g.j?.response?.body;
  const info = {
    label, http: g.http, contentType: g.contentType, json: !!g.j,
    resultCode: head?.resultCode, resultMsg: head?.resultMsg,
    bodyKeys: body && typeof body === 'object' ? Object.keys(body) : undefined,
    totalCount: body?.totalCount, numOfRows: body?.numOfRows, pageNo: body?.pageNo,
    itemsShape: body?.items === '' ? 'empty-string' : Array.isArray(body?.items?.item) ? 'array' : body?.items?.item ? 'object' : typeof body?.items,
    rows: it.length,
    fields: it[0] ? Object.entries(it[0]).map(([k, v]) => `${k}:${typeof v}`) : [],
    codes: [...new Set(it.map((x) => x.srtnCd))],
    dates: [...new Set(it.map((x) => x.basDt))].sort(),
    // 키가 섞일 수 있는 비JSON 본문은 serviceKey 를 가리고 앞부분만
    nonJsonHead: g.j ? undefined : g.text.replace(/serviceKey=[^&"<\s]+/gi, 'serviceKey=***').slice(0, 200),
  };
  console.log(JSON.stringify(info));
  return info;
}

describe.skipIf(!ON || !KEY)('7-3.4d 공공데이터포털 실제 응답(DB 없음)', () => {
  for (const [kind, code, name, base] of [['stock', '005930', '삼성전자', DATAGOKR_STOCK], ['etf', '069500', 'KODEX 200', DATAGOKR_ETF]] as const) {
    it(`${kind} ${code}(${name}): 경로·결과 코드·필드·단위·날짜 범위`, async () => {
      // 1) 어댑터 주소: [FROM, TO] 를 요청(endBasDt = TO 다음 날)
      const a = await call(datagokrUrl(KEY!, code, FROM, TO, kind));
      const sa = summary(`${kind}-adapter[${FROM}..${TO}]`, a);
      const it0 = items(a)[0];
      if (it0) console.log(JSON.stringify({ label: `${kind}-sample`, sample: items(a).slice(0, 2) })); // 공개 시세 원문(키 없음)
      const p = parseDatagokr(a.text, code, NOW);
      console.log(JSON.stringify({ label: `${kind}-parsed`, quotes: p.quotes.map((q) => `${q.date}=${q.close} ${q.currency}`), rejected: p.rejected, empty: !!p.empty }));

      // 2) 공식 의미 확인: endBasDt = TO 를 그대로 보내면 TO 가 빠져야 한다("작은")
      const b = await call(rawUrl(base, { likeSrtnCd: code, beginBasDt: FROM.replace(/-/g, ''), endBasDt: TO.replace(/-/g, '') }));
      const sb = summary(`${kind}-raw-endBasDt=${TO}`, b);
      const toDt = TO.replace(/-/g, '');
      const fromDt = FROM.replace(/-/g, '');
      console.log(JSON.stringify({
        label: `${kind}-range`,
        adapterHasFrom: sa.dates.includes(fromDt), adapterHasTo: sa.dates.includes(toDt),
        rawHasFrom: sb.dates.includes(fromDt), rawHasTo: sb.dates.includes(toDt),
        onlyInAdapter: sa.dates.filter((d) => !sb.dates.includes(d)),
      }));

      expect(a.http).toBe(200);
      expect(a.j?.response?.header?.resultCode).toBe('00');
      expect(sa.codes).toContain(code);
    });
  }

  it('주말만 조회 vs 없는 종목 코드(평일): 결과 구분', async () => {
    const w = await call(datagokrUrl(KEY!, '005930', '2026-11-28', '2026-11-29')); // 토·일 → endBasDt 11-30(제외)
    summary('weekend', w);
    console.log(JSON.stringify({ label: 'weekend-parsed', ...parseDatagokr(w.text, '005930', NOW) }));
    const n = await call(datagokrUrl(KEY!, '999999', '2026-11-27', '2026-11-27'));
    summary('unknown-code', n);
    console.log(JSON.stringify({ label: 'unknown-parsed', ...parseDatagokr(n.text, '999999', NOW) }));
    expect(w.http).toBe(200);
    expect(n.http).toBe(200);
  });
});
