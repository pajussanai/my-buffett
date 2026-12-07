// Phase 7-3.2 수집 Worker: Cron(UTC↔KST)·작업별 독립 실행·중복 실행 차단·재시도·검증·실패 시 미저장·관리자 경로(모의 DB·모의 응답)
import apiConfig from '../wrangler.jsonc?raw';
import ingestConfig from '../wrangler.ingest.jsonc?raw';
import { describe, expect, it } from 'vitest';
import type { Db, Rows, Statement } from '../src/db';
import { cronMatches, JOBS, jobForCron } from '../src/ingest/jobs';
import { runJob, type RunDeps } from '../src/ingest/run';
import { adminHandler, type IngestDeps, scheduledRun } from '../src/ingest/worker';

// ───────────── 모의 DB: 문장 텍스트로 응답 ─────────────
class ScriptDb implements Db {
  calls: Statement[][] = [];
  constructor(private respond: (s: Statement) => Rows | Error) {}
  async transaction(statements: Statement[]): Promise<Rows[]> {
    this.calls.push(statements);
    return statements.map((s) => {
      const r = this.respond(s);
      if (r instanceof Error) throw r;
      return r;
    });
  }
  texts() {
    return this.calls.flat().map((s) => s.text);
  }
  find(fragment: string) {
    return this.calls.flat().find((s) => s.text.includes(fragment));
  }
}
const dbErr = (code: string) => Object.assign(new Error(code), { code });
const instruments = [
  { id: 'KRX:005930', currency: 'KRW', kind: 'stock', source_id: 'datagokr', source_symbol: '005930' },
  { id: 'KRX:069500', currency: 'KRW', kind: 'etf', source_id: 'datagokr', source_symbol: '069500' },
  { id: 'NYSE:BRK.B', currency: 'USD', kind: 'stock', source_id: 'tiingo', source_symbol: 'BRK-B' },
  { id: 'UPBIT:KRW-BTC', currency: 'KRW', kind: 'crypto', source_id: 'upbit', source_symbol: 'KRW-BTC' },
];
function makeDb(opts: { previous?: Rows; lockTaken?: boolean } = {}) {
  return new ScriptDb((s) => {
    if (s.text.startsWith("update ingest_log set status = 'failed'")) return [];
    if (s.text.startsWith('insert into ingest_log')) return opts.lockTaken ? dbErr('23505') : [{ id: 7 }];
    if (s.text.startsWith('select id, currency')) return instruments;
    if (s.text.includes('from instrument_price_daily where instrument_id = any')) return opts.previous ?? [];
    if (s.text.includes('from fx_daily')) return [];
    return [];
  });
}
const NOW = new Date('2026-12-02T05:00:00Z'); // KST 12-02(수) 14:00
const kr = (code: string, basDt: string, clpr: string) =>
  JSON.stringify({ response: { header: { resultCode: '00' }, body: { items: { item: [{ basDt, srtnCd: code, clpr }] } } } });
function deps(db: Db, fetchImpl: (url: string, init?: RequestInit) => Promise<Response>, keys: RunDeps['keys'] = { datagokr: 'K1', tiingo: 'K2' }): RunDeps {
  // 이 파일의 runJob 시험은 저장값이 없는 대상도 호출하는 경로(PC 초기 백필 모드). 일별(Worker) 모드는 ingest-daily.test.ts
  return { db, fetch: fetchImpl, now: () => NOW, keys, fxCurrencies: ['USD', 'JPY'], sleep: async () => undefined, mode: 'backfill' };
}
const ok = (body: string) => new Response(body, { status: 200 });

describe('Cron: UTC 설정 ↔ KST 일정', () => {
  // 2주 동안 1분 단위로 돌려 실제 일치 시각을 KST 로 바꿔 확인
  function kstHits(cron: string): string[] {
    const out: string[] = [];
    const start = Date.parse('2026-11-30T00:00:00Z'); // 월
    for (let t = start; t < start + 14 * 86_400_000; t += 60_000) {
      const at = new Date(t);
      if (!cronMatches(cron, at)) continue;
      const k = new Date(t + 9 * 3600_000);
      out.push(`${['일', '월', '화', '수', '목', '금', '토'][k.getUTCDay()]} ${String(k.getUTCHours()).padStart(2, '0')}:${String(k.getUTCMinutes()).padStart(2, '0')}`);
    }
    return out;
  }
  it('환율 매일 07:30, 코인 매일 09:10, 국내 화~토 14:00, 미국 화~토 08:00(UTC 전날 월~금 23:00)', () => {
    const week = (days: string[], hm: string) => [...days, ...days].map((d) => `${d} ${hm}`);
    // 범위는 UTC 월 00:00(= KST 월 09:00)부터 2주 — 첫 환율 실행은 UTC 월 22:30 = KST 화 07:30
    expect(kstHits(JOBS.fx.cron)).toEqual(week(['화', '수', '목', '금', '토', '일', '월'], '07:30'));
    expect(kstHits(JOBS.crypto.cron)).toEqual(week(['월', '화', '수', '목', '금', '토', '일'], '09:10'));
    expect(kstHits(JOBS.kr.cron)).toEqual(week(['화', '수', '목', '금', '토'], '14:00'));
    expect(kstHits(JOBS.us.cron)).toEqual(week(['화', '수', '목', '금', '토'], '08:00'));
  });
  it('wrangler.ingest.jsonc 의 crons = 작업 표, 사용자 API 설정에는 수집 Cron·비밀값 없음', () => {
    const crons = JSON.parse(/"crons":\s*(\[[^\]]*\])/.exec(ingestConfig)![1]!) as string[];
    expect(crons.sort()).toEqual(Object.values(JOBS).map((j) => j.cron).sort());
    expect(crons.map(jobForCron)).not.toContain(null);
    expect(ingestConfig).toMatch(/"main":\s*"src\/ingest\/worker\.ts"/);
    expect(ingestConfig).toMatch(/"workers_dev":\s*false/);
    expect(apiConfig).not.toMatch(/triggers|crons|INGEST|TIINGO|DATAGOKR/);
    expect(apiConfig).toMatch(/"main":\s*"src\/index\.ts"/);
  });
});

describe('runJob', () => {
  it('국내: 종목마다 독립 — 한 종목 서버 오류(4회 재시도 후 포기)여도 다른 종목은 저장, 결과 partial', async () => {
    const db = makeDb({ previous: [{ key: 'KRX:005930', date: '2026-11-27', value: '75000' }] });
    const calls: string[] = [];
    const r = await runJob('kr', deps(db, async (url) => {
      calls.push(url);
      return url.includes('069500') ? new Response('x', { status: 503 }) : ok(kr('005930', '20261201', '75800'));
    }));
    expect(r.status).toBe('partial');
    expect(calls.filter((u) => u.includes('069500'))).toHaveLength(4);
    const up = db.find('insert into instrument_price_daily')!;
    expect(JSON.parse(up.params[0] as string)).toEqual([
      { instrument_id: 'KRX:005930', price_date: '2026-12-01', close: '75800', currency: 'KRW', source_id: 'datagokr', as_of: '2026-12-01T06:30:00Z' },
    ]);
    const fin = db.find('update ingest_log set status = $2')!;
    expect(fin.params.slice(1, 3)).toEqual(['partial', 1]);
    expect(String(fin.params[3])).toBe('server: KRX:069500');
    expect(String(fin.params[3])).not.toContain('K1'); // 키·주소 없음
  });

  it('중복 실행 차단: 실행 중 기록이 있으면(23505) skipped, 호출·저장 없음', async () => {
    const db = makeDb({ lockTaken: true });
    let n = 0;
    const r = await runJob('kr', deps(db, async () => (n++, ok('[]'))));
    expect([r.status, n]).toEqual(['skipped', 0]);
    expect(db.texts().some((t) => t.includes('instrument_price_daily'))).toBe(false);
  });

  it('최종 실패: 네트워크 오류가 계속되면 failed, 저장 문장 없음(이전 정상 시세 보존)', async () => {
    const db = makeDb();
    const r = await runJob('crypto', deps(db, async () => {
      throw new TypeError('fetch failed');
    }));
    expect(r.status).toBe('failed');
    expect(db.texts().some((t) => t.startsWith('insert into instrument_price_daily'))).toBe(false);
    expect(db.find('update ingest_log set status = $2')!.params[1]).toBe('failed');
  });

  it('비정상 변동 격리(직전 75,000 → 7,500 보류), 미래 날짜 거부, 통화 불일치 거부', async () => {
    const db = makeDb({ previous: [{ key: 'KRX:005930', date: '2026-11-27', value: '75000' }] });
    const r = await runJob('kr', deps(db, async (url) =>
      ok(url.includes('005930') ? kr('005930', '20261201', '7500') : kr('069500', '20261204', '35000')), // 12-04(금) = 기준일 뒤
    ));
    const reasons = r.rejected.map((x) => `${x.key}:${x.reason}`).sort();
    expect(reasons).toEqual(['KRX:005930:suspicious_jump', 'KRX:069500:future_date']);
    expect(r.status).toBe('failed');
    expect(db.texts().some((t) => t.startsWith('insert into instrument_price_daily'))).toBe(false);

    // 통화 불일치: USD 종목인데 공급자가 KRW 값을 주는 경우 → 저장 안 함
    const db2 = new ScriptDb((s) =>
      s.text.startsWith('insert into ingest_log') ? [{ id: 1 }] : s.text.startsWith('select id, currency') ? [{ ...instruments[0], currency: 'USD' }] : [],
    );
    const r2 = await runJob('kr', deps(db2, async () => ok(kr('005930', '20261201', '75800'))));
    expect(r2.rejected.map((x) => x.reason)).toEqual(['currency_mismatch']);
    expect(db2.texts().some((t) => t.startsWith('insert into instrument_price_daily'))).toBe(false);
  });

  it('미국: 키는 헤더로(주소에 없음), 키 없으면 호출 없이 실패 기록 / 코인: 끝난 봉만', async () => {
    const db = makeDb();
    const seen: { url: string; auth: string | null }[] = [];
    const r = await runJob('us', deps(db, async (url, init) => {
      seen.push({ url, auth: new Headers(init?.headers).get('authorization') });
      return ok(JSON.stringify([{ date: '2026-12-01T00:00:00.000Z', close: 470.5 }]));
    }));
    expect(r.status).toBe('ok');
    expect(seen[0]!.url).toContain('/brk-b/prices?startDate=');
    expect(seen[0]!.url).not.toContain('K2');
    expect(seen[0]!.auth).toBe('Token K2');
    expect(JSON.parse(db.find('insert into instrument_price_daily')!.params[0] as string)[0]).toMatchObject({ instrument_id: 'NYSE:BRK.B', close: '470.5', currency: 'USD' });

    // 키가 없으면 작업 전체를 끈다: DB(잠금·기록)·외부 호출 없이 skipped
    let called = 0;
    const noKeyDb = makeDb();
    const r2 = await runJob('us', deps(noKeyDb, async () => (called++, ok('[]')), {}));
    expect([r2.status, called, noKeyDb.calls.length, r2.rejected[0]]).toEqual(['skipped', 0, 0, { key: 'us', reason: 'auth', detail: 'missing_key' }]);

    const db3 = makeDb({ previous: [{ key: 'UPBIT:KRW-BTC', date: '2026-11-30', value: '80000000' }] });
    const r3 = await runJob('crypto', deps(db3, async () =>
      ok(JSON.stringify([
        { market: 'KRW-BTC', candle_date_time_kst: '2026-12-02T09:00:00', trade_price: 81000000 },
        { market: 'KRW-BTC', candle_date_time_kst: '2026-12-01T09:00:00', trade_price: 80500000 },
      ])),
    ));
    expect(r3.status).toBe('ok');
    expect(JSON.parse(db3.find('insert into instrument_price_daily')!.params[0] as string).map((x: any) => x.price_date)).toEqual(['2026-12-01']);
  });

  it('환율: 기본 통화 + 종목 통화(USD), Frankfurter 응답 날짜로 저장', async () => {
    const db = makeDb();
    const urls: string[] = [];
    const r = await runJob('fx', deps(db, async (url) => {
      urls.push(url);
      const base = /base=([A-Z]{3})/.exec(url)![1];
      return ok(JSON.stringify({ amount: 1, base, start_date: '2026-11-25', end_date: '2026-12-01', rates: { '2026-12-01': { KRW: base === 'USD' ? 1331.2 : 8.9 } } }));
    }));
    expect(urls.map((u) => /base=([A-Z]{3})/.exec(u)![1])).toEqual(['JPY', 'USD']);
    expect(r.status).toBe('ok');
    expect(JSON.parse(db.find('insert into fx_daily')!.params[0] as string).map((x: any) => [x.base, x.rate_date, x.rate])).toEqual([
      ['JPY', '2026-12-01', '8.9'],
      ['USD', '2026-12-01', '1331.2'],
    ]);
  });
});

describe('예약 실행·관리자 경로', () => {
  const base = (db: Db | null, token?: string): IngestDeps => ({ db, adminToken: token, log: () => undefined, run: { fetch: async () => ok('[]'), now: () => NOW, keys: {}, fxCurrencies: [] } });

  it('scheduled: 알 수 없는 Cron 무시, DB 설정 없으면 실행 안 함, 결과 로그에 키·주소 없음', async () => {
    const logs: Record<string, unknown>[] = [];
    await scheduledRun('* * * * *', { ...base(makeDb()), log: (o) => logs.push(o) });
    await scheduledRun(JOBS.kr.cron, { ...base(null), log: (o) => logs.push(o) });
    await scheduledRun(JOBS.kr.cron, { ...base(makeDb()), log: (o) => logs.push(o) });
    expect(logs.map((l) => l.status)).toEqual(['unknown_cron', 'not_configured', 'skipped']); // 국내 키 없음 → 꺼짐
    expect(logs[2]!.reason).toBe('missing_key');
    expect(JSON.stringify(logs)).not.toMatch(/K1|K2|serviceKey|token/i);
  });

  it('관리자 경로: 토큰 없음 503·틀린 토큰 401, 수동 실행 작업 검증', async () => {
    const h0 = adminHandler(base(makeDb()));
    expect((await h0(new Request('http://x/admin/runs'))).status).toBe(503);
    const h = adminHandler(base(makeDb(), 'admin-secret'));
    expect((await h(new Request('http://x/admin/runs', { headers: { authorization: 'Bearer wrong' } }))).status).toBe(401);
    expect((await h(new Request('http://x/health'))).status).toBe(200);
    const bad = await h(new Request('http://x/admin/run?job=all', { method: 'POST', headers: { authorization: 'Bearer admin-secret' } }));
    expect(bad.status).toBe(400);
    const run = await h(new Request('http://x/admin/run?job=fx', { method: 'POST', headers: { authorization: 'Bearer admin-secret' } }));
    expect(((await run.json()) as any).job).toBe('fx');
  });

  it('종목 등록: 거래소 기본 기호(BRK.B)와 출처 기호(BRK-B) 분리, 통화 불일치·잘못된 기호 거부, 중복 409', async () => {
    const inserted: unknown[][] = [];
    let mode: 'ok' | 'dupSymbol' | 'dupId' = 'ok';
    const db = new ScriptDb((s) => {
      if (s.text.startsWith('insert into instrument ')) {
        inserted.push(s.params);
        if (mode === 'dupId') return dbErr('23505');
        return mode === 'dupSymbol' ? [] : [{ id: s.params[0] }];
      }
      return [];
    });
    const h = adminHandler(base(db, 't'));
    const post = (body: unknown) =>
      h(new Request('http://x/admin/instruments', { method: 'POST', headers: { authorization: 'Bearer t' }, body: JSON.stringify(body) }));
    const brk = { exchange: 'NYSE', symbol: 'BRK.B', name: 'Berkshire Hathaway B', kind: 'stock', source_id: 'tiingo', source_symbol: 'BRK-B', alt_symbols: { massive: 'BRK.B' } };
    expect((await post(brk)).status).toBe(201);
    expect(inserted[0]!.slice(0, 7)).toEqual(['NYSE:BRK.B', 'Berkshire Hathaway B', 'stock', 'USD', 'tiingo', 'BRK-B', '{"massive":"BRK.B"}']);
    expect((await post({ exchange: 'KRX', symbol: '005930', name: '삼성전자', kind: 'stock', source_id: 'datagokr', source_symbol: '005930' })).status).toBe(201);
    for (const [patch, field] of [
      [{ currency: 'KRW' }, 'currency'],
      [{ source_symbol: 'BRK.B' }, 'source_symbol'], // Tiingo 는 하이픈 표기
      [{ symbol: 'brk b' }, 'symbol'],
      [{ kind: 'crypto' }, 'kind'],
      [{ source_id: 'upbit' }, 'source_id'],
      [{ alt_symbols: { tiingo: 'BRK-B' } }, 'alt_symbols'], // 기본 출처와 같은 대체 출처
      [{ exchange: 'LSE' }, 'exchange'],
    ] as const) {
      const res = await post({ ...brk, ...patch });
      expect([res.status, ((await res.json()) as any).field], JSON.stringify(patch)).toEqual([400, field]);
    }
    mode = 'dupSymbol';
    expect(((await (await post(brk)).json()) as any).field).toBe('duplicate_symbol');
    mode = 'dupId';
    expect(((await (await post(brk)).json()) as any).field).toBe('duplicate_id');
  });

  it('종목 수정: 이름·활성·대체 기호만, 통화·출처 변경 거부', async () => {
    const db = new ScriptDb((s) => (s.text.startsWith('select id, name') ? [{ id: 'NYSE:BRK.B', source_id: 'tiingo' }] : s.text.startsWith('update instrument') ? [{ id: 'NYSE:BRK.B' }] : []));
    const h = adminHandler(base(db, 't'));
    const patch = (body: unknown) =>
      h(new Request('http://x/admin/instruments/NYSE%3ABRK.B', { method: 'PATCH', headers: { authorization: 'Bearer t' }, body: JSON.stringify(body) }));
    expect((await patch({ is_active: false })).status).toBe(200);
    expect((await patch({ currency: 'KRW' })).status).toBe(400);
    expect((await patch({ source_symbol: 'BRK-A' })).status).toBe(400);
  });
});
